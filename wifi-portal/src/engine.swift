// Signs in to a Wi-Fi captive portal. Loads Apple's probe URL in a hidden
// WebKit view (the portal redirects it to the sign-in page), injects accept.js
// into every frame to tick "I agree" boxes and press accept/connect, and
// re-checks the probe every 3 s until it answers "Success".
//   wifi-portal-engine [--show] <accept.js> [recipes.json]
// Exit: 0 online, 2 found nothing to press, 3 page needs typing, 4 still
// offline after pressing, 64 usage.
import AppKit
import WebKit

func log(_ s: String) { print(s); fflush(stdout) }

let probeURL = URL(string: "http://captive.apple.com/hotspot-detect.html")!
let giveUpAfter: TimeInterval = 75

var argv = Array(CommandLine.arguments.dropFirst())
let show = argv.contains("--show")
argv.removeAll { $0 == "--show" }
guard let jsPath = argv.first, let acceptJS = try? String(contentsOfFile: jsPath, encoding: .utf8) else {
  FileHandle.standardError.write(Data("usage: wifi-portal-engine [--show] <accept.js> [recipes.json]\n".utf8))
  exit(64)
}
var recipes = "[]"
if argv.count > 1, let data = FileManager.default.contents(atPath: argv[1]) {
  if (try? JSONSerialization.jsonObject(with: data)) is [Any] {
    recipes = String(decoding: data, as: UTF8.self)
  } else {
    log("ignoring \(argv[1]): not a JSON array")
  }
}

final class Engine: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  let web: WKWebView
  let started = Date()
  var presses: [String] = []
  var needs: [String] = []
  var lastError: String?
  let probe: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    c.timeoutIntervalForRequest = 5
    return URLSession(configuration: c)
  }()

  init(acceptJS: String, recipes: String) {
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    // Some portals refuse browsers they don't recognise.
    cfg.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
    if #available(macOS 14, *) { cfg.preferences.inactiveSchedulingPolicy = .none }  // don't throttle the hidden page
    let ucc = cfg.userContentController
    ucc.addUserScript(WKUserScript(source: "window.__wifiPortalRecipes = \(recipes);",
                                   injectionTime: .atDocumentStart, forMainFrameOnly: false))
    ucc.addUserScript(WKUserScript(source: acceptJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
    web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: cfg)
    super.init()
    ucc.add(self, name: "wifiPortal")
    web.navigationDelegate = self
    web.uiDelegate = self
  }

  func run() {
    web.load(URLRequest(url: probeURL))
    Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.check() }
  }

  func check() {
    probe.dataTask(with: probeURL) { data, _, _ in
      let online = data.map { String(decoding: $0, as: UTF8.self).contains("<TITLE>Success</TITLE>") } ?? false
      DispatchQueue.main.async { self.checked(online: online) }
    }.resume()
  }

  func checked(online: Bool) {
    if online {
      log(presses.isEmpty ? "online without pressing anything" : "online after pressing: \(presses.joined(separator: " → "))")
      exit(0)
    }
    guard Date().timeIntervalSince(started) > giveUpAfter else { return }
    if presses.isEmpty && !needs.isEmpty { log("needs input: \(needs.joined(separator: ", "))"); exit(3) }
    if presses.isEmpty { log("found nothing to press" + (lastError.map { " (last error: \($0))" } ?? "")); exit(2) }
    log("still offline after pressing: \(presses.joined(separator: " → "))")
    exit(4)
  }

  // Reports from accept.js: {kind, detail, source, host}.
  func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let m = message.body as? [String: Any], let kind = m["kind"] as? String else { return }
    let host = m["host"] as? String ?? "?"
    let detail = m["detail"] as? String ?? ""
    let source = (m["source"] as? String).map { " [\($0)]" } ?? ""
    switch kind {
    case "clicked":
      presses.append("\"\(detail)\"")
      log("\(host): pressed \"\(detail)\"\(source)")
    case "ticked":
      log("\(host): ticked \"\(detail)\"\(source)")
    case "needs-input":
      if !needs.contains(detail) { needs.append(detail); log("\(host): needs input: \(detail)") }
    default:
      log("\(host): \(kind) \(detail)")
    }
  }

  func webView(_ w: WKWebView, didFinish nav: WKNavigation!) {
    log("loaded \(w.url?.absoluteString ?? "?")")
  }
  func webView(_ w: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError e: Error) { failed(e) }
  func webView(_ w: WKWebView, didFail nav: WKNavigation!, withError e: Error) { failed(e) }
  func failed(_ e: Error) {
    let ns = e as NSError
    if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
    lastError = ns.localizedDescription
    log("load failed: \(ns.localizedDescription)")
  }

  // Links that open a new window load in this one instead.
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
               windowFeatures f: WKWindowFeatures) -> WKWebView? {
    w.load(a.request)
    return nil
  }
  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage msg: String, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping () -> Void) {
    log("alert: \(msg)")
    completionHandler()
  }
  // "Do you accept the terms?" gets OK; anything about money gets Cancel.
  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage msg: String, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping (Bool) -> Void) {
    let ok = msg.range(of: #"pay|purchase|charge|buy|price|[$€£¥]"#, options: [.regularExpression, .caseInsensitive]) == nil
    log("confirm: \(msg) → \(ok ? "OK" : "Cancel")")
    completionHandler(ok)
  }
}

let app = NSApplication.shared
app.setActivationPolicy(show ? .regular : .accessory)
let engine = Engine(acceptJS: acceptJS, recipes: recipes)
// The view lives in a window so the page behaves as if it's on screen; hidden
// runs put the window far off screen.
let window = NSWindow(
  contentRect: show ? NSRect(x: 120, y: 120, width: 1024, height: 768) : NSRect(x: -30000, y: -30000, width: 1024, height: 768),
  styleMask: show ? [.titled, .closable, .resizable, .miniaturizable] : [.borderless],
  backing: .buffered, defer: false)
window.contentView = engine.web
if show {
  window.title = "wifi-portal"
  window.makeKeyAndOrderFront(nil)
  app.activate(ignoringOtherApps: true)
} else {
  window.orderBack(nil)
}
engine.run()
app.run()
