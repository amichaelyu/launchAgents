// Wi-Fi Portal.app, the engine behind wifi-portal. build.sh wraps it in an app
// bundle so its notifications say "Wi-Fi Portal" and have their own entry in
// System Settings › Notifications.
//
//   wifi-portal-engine auto [--show] [recipes.json]
//       Sign in: load the probe URL in a hidden WebKit view (the network
//       redirects it to the sign-in page), inject accept.js into every frame to
//       wait out ads, tick "I agree" boxes and press accept/connect, and
//       re-check the probe every 1.5 s until it answers "Success". Posts a
//       notification with the result. Exit: 0 online, 2 found nothing to press,
//       3 page needs typing, 4 still offline after pressing. --show makes the
//       view visible.
//   wifi-portal-engine
//       No arguments, which is how macOS launches it when you click one of its
//       notifications: open that sign-in page in the default browser.
//   wifi-portal-engine allow-notifications   ask macOS for permission to notify
//   wifi-portal-engine make-icon <out.png>   draw the app icon (build.sh)
//
// WIFI_PORTAL_PROBE replaces Apple's probe URL, to test against a fake portal.
import AppKit
import UserNotifications
import WebKit

func log(_ s: String) { print(s); fflush(stdout) }

let defaultProbe = URL(string: ProcessInfo.processInfo.environment["WIFI_PORTAL_PROBE"]
                       ?? "http://captive.apple.com/hotspot-detect.html")!
let giveUpAfter: TimeInterval = 75      // with nothing happening
let needsTypingAfter: TimeInterval = 4  // a page that only goes further with typing
let adGrace: TimeInterval = 20          // keep going this long after an ad stops
let adMaxWait: TimeInterval = 240       // but never longer than this in all
let stalledAfter: TimeInterval = 12     // pressed something, then nothing: reload
let maxReloads = 2

/// Mutes every video and audio element (ads) before it can make a sound.
/// Injected at document start into every frame.
let muteJS = """
(() => {
  const mute = (el) => { try { el.muted = true; el.volume = 0; } catch (e) {} };
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () { mute(this); return play.apply(this, arguments); };
  // Autoplay doesn't go through play(); 'play' and 'volumechange' don't bubble, so capture them.
  document.addEventListener('play', (e) => mute(e.target), true);
  document.addEventListener('loadstart', (e) => mute(e.target), true);
  document.addEventListener('volumechange', (e) => { if (!e.target.muted) mute(e.target); }, true);
})();
"""

let probeSession: URLSession = {
  let c = URLSessionConfiguration.ephemeral
  c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
  c.timeoutIntervalForRequest = 5
  return URLSession(configuration: c)
}()

/// Whether the probe URL gets through (Apple's "Success" page). Calls back on the main queue.
func isOnline(_ probe: URL, _ done: @escaping (Bool) -> Void) {
  probeSession.dataTask(with: probe) { data, _, _ in
    let online = data.map { String(decoding: $0, as: UTF8.self).contains("<TITLE>Success</TITLE>") } ?? false
    DispatchQueue.main.async { done(online) }
  }.resume()
}

func webConfiguration() -> WKWebViewConfiguration {
  let cfg = WKWebViewConfiguration()
  cfg.websiteDataStore = .nonPersistent()
  // Some portals refuse browsers they don't recognise.
  cfg.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
  cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
  cfg.mediaTypesRequiringUserActionForPlayback = []   // let video ads play by themselves
  return cfg
}

// MARK: - Notifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Notifier()
  let center = UNUserNotificationCenter.current()
  var onClick: ((URL) -> Void)?

  /// Posts a notification (replacing the previous one); clicking it opens
  /// `url` in the default browser. Calls `done` once posted, or after 3 s.
  func post(_ title: String, _ body: String, url: URL, then done: @escaping () -> Void) {
    log("notify: \(title): \(body)")
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.userInfo = ["url": url.absoluteString]
    var finished = false
    let finish = { if !finished { finished = true; done() } }
    center.add(UNNotificationRequest(identifier: "wifi-portal", content: content, trigger: nil)) { error in
      if let error { log("notification not shown: \(error.localizedDescription)") }
      DispatchQueue.main.async(execute: finish)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: finish)
  }

  func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler done: @escaping () -> Void) {
    let url = (response.notification.request.content.userInfo["url"] as? String).flatMap(URL.init(string:))
    DispatchQueue.main.async { self.onClick?(url ?? defaultProbe) }
    done()
  }

  func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                              withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    done([.banner, .list])
  }
}

// MARK: - Automatic sign-in

final class Engine: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  let web: WKWebView
  let window: NSWindow
  let probe: URL
  let started = Date()
  var presses: [String] = []
  var needs: [String] = []
  var lastError: String?
  var portalURL: URL?          // where the probe got redirected: the sign-in page
  var needsSince: Date?
  var lastAd: Date?
  var lastActivity = Date()    // last press, tick or ad report
  var reloads = 0
  var blocked: [String] = []   // labels pressed 3 times without getting through; skipped from then on
  var done = false
  let show: Bool
  var popups: [(view: WKWebView, window: NSWindow)] = []
  let acceptJS: String
  let recipes: String

  init(acceptJS: String, recipes: String, probe: URL, show: Bool) {
    self.probe = probe
    self.show = show
    self.acceptJS = acceptJS
    self.recipes = recipes
    let cfg = webConfiguration()
    if #available(macOS 14, *) { cfg.preferences.inactiveSchedulingPolicy = .none }  // don't throttle the hidden page
    web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: cfg)
    // The view lives in a window so the page behaves as if it's on screen;
    // hidden runs put the window far off screen.
    window = NSWindow(
      contentRect: show ? NSRect(x: 120, y: 120, width: 1024, height: 768) : NSRect(x: -30000, y: -30000, width: 1024, height: 768),
      styleMask: show ? [.titled, .closable, .resizable, .miniaturizable] : [.borderless],
      backing: .buffered, defer: false)
    super.init()
    installScripts()
    cfg.userContentController.add(self, name: "wifiPortal")
    web.navigationDelegate = self
    web.uiDelegate = self
    window.contentView = web
    window.isReleasedWhenClosed = false
    if show {
      window.title = "wifi-portal (automatic)"
      NSApp.setActivationPolicy(.regular)
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      window.orderBack(nil)
    }
  }

  /// The scripts every frame gets; reinstalled when `blocked` grows, so pages
  /// loaded from then on skip those labels.
  func installScripts() {
    let ucc = web.configuration.userContentController
    ucc.removeAllUserScripts()
    let blockedJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: blocked)) ?? Data("[]".utf8), as: UTF8.self)
    ucc.addUserScript(WKUserScript(source: muteJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    ucc.addUserScript(WKUserScript(source: "window.__wifiPortalRecipes = \(recipes); window.__wifiPortalBlocked = \(blockedJSON);",
                                   injectionTime: .atDocumentStart, forMainFrameOnly: false))
    ucc.addUserScript(WKUserScript(source: acceptJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
  }

  /// What was pressed, for logs and notifications: repeats collapsed
  /// ("Login" ×3), and only the last four.
  var pressSummary: String {
    var groups: [(String, Int)] = []
    for p in presses {
      if let last = groups.last, last.0 == p { groups[groups.count - 1].1 += 1 } else { groups.append((p, 1)) }
    }
    let parts = groups.suffix(4).map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 }
    return (groups.count > 4 ? "… → " : "") + parts.joined(separator: " → ")
  }

  func run() {
    web.load(URLRequest(url: probe))
    Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
      guard let self, !self.done else { return }
      isOnline(self.probe) { self.checked(online: $0) }
    }
  }

  /// When to give up: 75 s from the start, or longer while an ad plays.
  var deadline: Date {
    let base = started.addingTimeInterval(giveUpAfter)
    guard let lastAd else { return base }
    return min(max(base, lastAd.addingTimeInterval(adGrace)), started.addingTimeInterval(adMaxWait))
  }

  func checked(online: Bool) {
    guard !done else { return }
    if online {
      if presses.isEmpty {
        log("online without pressing anything")
        finish(0, nil)
      } else {
        log("online after pressing: \(pressSummary)")
        finish(0, ("Signed in to Wi-Fi", "Pressed \(pressSummary)"))
      }
      return
    }
    let now = Date()
    let adRecently = lastAd.map { now.timeIntervalSince($0) < 5 } ?? false
    // Nothing pressed, no ad, and the page has wanted typing for a few seconds:
    // tell you now instead of waiting out the clock.
    let onlyTyping = presses.isEmpty && !adRecently && needsSince.map { now.timeIntervalSince($0) >= needsTypingAfter } ?? false
    // Pressed something and the page went quiet without letting us through
    // (pressed too early, an error page): start over from the sign-in page.
    if !presses.isEmpty && reloads < maxReloads && now.timeIntervalSince(lastActivity) > stalledAfter && now < deadline {
      reloads += 1
      lastActivity = now
      log("still offline and nothing left to press; reloading the sign-in page (\(reloads)/\(maxReloads))")
      web.load(URLRequest(url: probe))
      return
    }
    guard onlyTyping || now > deadline else { return }
    if presses.isEmpty && !needs.isEmpty {
      log("needs input: \(needs.joined(separator: ", "))")
      finish(3, ("Wi-Fi sign-in needs you", "The sign-in page asks for \(needs.joined(separator: ", ")). Click to open it."))
    } else if presses.isEmpty {
      log("found nothing to press" + (lastError.map { " (last error: \($0))" } ?? ""))
      finish(2, ("Couldn't sign in to Wi-Fi", "Found nothing to press. Click to open the sign-in page."))
    } else {
      log("still offline after pressing: \(pressSummary)")
      finish(4, ("Couldn't sign in to Wi-Fi", "Still offline after pressing \(pressSummary). Click to open the sign-in page."))
    }
  }

  /// Notifies (clicking it opens the sign-in page in the browser), then exits.
  func finish(_ code: Int32, _ note: (String, String)?) {
    done = true
    guard let (title, body) = note else { exit(code) }
    Notifier.shared.post(title, body, url: portalURL ?? probe) { exit(code) }
  }

  // Reports from accept.js: {kind, detail, source, host}.
  func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let m = message.body as? [String: Any], let kind = m["kind"] as? String else { return }
    let host = m["host"] as? String ?? "?"
    let detail = m["detail"] as? String ?? ""
    let source = (m["source"] as? String).map { " [\($0)]" } ?? ""
    if ["clicked", "ticked", "ad", "scrolled"].contains(kind) { lastActivity = Date() }
    switch kind {
    case "clicked":
      presses.append("\"\(detail)\"")
      log("\(host): pressed \"\(detail)\"\(source)")
      // Pressed 3 times (each page load forgets) and still here: stop pressing it.
      if presses.filter({ $0 == "\"\(detail)\"" }).count >= 3 && !blocked.contains(detail) {
        blocked.append(detail)
        installScripts()
        log("pressed \"\(detail)\" 3 times without getting through; skipping it from now on")
      }
    case "ticked":
      log("\(host): ticked \"\(detail)\"\(source)")
    case "needs-input":
      if needsSince == nil { needsSince = Date() }
      if !needs.contains(detail) { needs.append(detail); log("\(host): needs input: \(detail)") }
    case "ad":
      lastAd = Date()
      if m["log"] as? Bool ?? false { log("\(host): waiting for the ad: \(detail)") }
      // An ad in a frame or pop-up: hold the main page too, so it doesn't press Continue early.
      if !message.frameInfo.isMainFrame || message.webView !== web {
        web.evaluateJavaScript("window.__wifiPortalHoldUntil = Date.now() + 4000", completionHandler: nil)
      }
    default:
      log("\(host): \(kind) \(detail)")
    }
  }

  func webView(_ w: WKWebView, didFinish nav: WKNavigation!) {
    guard w === web else { log("pop-up loaded \(w.url?.absoluteString ?? "?")"); return }
    log("loaded \(w.url?.absoluteString ?? "?")")
    if portalURL == nil, let url = w.url, url != probe { portalURL = url }
  }
  func webView(_ w: WKWebView, didFailProvisionalNavigation nav: WKNavigation!, withError e: Error) { failed(e) }
  func webView(_ w: WKWebView, didFail nav: WKNavigation!, withError e: Error) { failed(e) }
  func failed(_ e: Error) {
    let ns = e as NSError
    if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && ns.code == 102) { return }
    lastError = ns.localizedDescription
    log("load failed: \(ns.localizedDescription)")
  }

  // Pop-up windows get a real (hidden) window, so a page that plays its ad in
  // one and waits for it to report back (Boingo) keeps working. They share the
  // main view's configuration, so accept.js and the mute script run there too.
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
               windowFeatures f: WKWindowFeatures) -> WKWebView? {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
    view.navigationDelegate = self
    view.uiDelegate = self
    let window = NSWindow(
      contentRect: show ? NSRect(x: 240, y: 240, width: 800, height: 600) : NSRect(x: -30000, y: -30000, width: 800, height: 600),
      styleMask: show ? [.titled, .closable, .resizable] : [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    if show { window.title = "wifi-portal (pop-up)"; window.orderFront(nil) } else { window.orderBack(nil) }
    popups.append((view, window))
    log("pop-up opened: \(a.request.url?.absoluteString ?? "?")")
    return view
  }
  func webViewDidClose(_ w: WKWebView) {
    guard let i = popups.firstIndex(where: { $0.view === w }) else { return }
    log("pop-up closed")
    popups[i].window.orderOut(nil)
    popups.remove(at: i)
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

// MARK: - Icon

/// White Wi-Fi symbol on a blue rounded square, 1024 px, for build.sh.
func makeIcon(_ path: String) -> Bool {
  guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0) else { return false }
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  // macOS icon grid: an 824 px rounded square centred in the 1024 px canvas.
  let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
  NSGradient(starting: NSColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: 1),
             ending: NSColor(srgbRed: 0.04, green: 0.34, blue: 0.86, alpha: 1))?.draw(in: tile, angle: -90)
  let config = NSImage.SymbolConfiguration(pointSize: 430, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
  if let symbol = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let s = symbol.size
    symbol.draw(in: NSRect(x: 512 - s.width / 2, y: 500 - s.height / 2, width: s.width, height: s.height))
  }
  NSGraphicsContext.restoreGraphicsState()
  guard let png = rep.representation(using: .png, properties: [:]) else { return false }
  return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}

// MARK: - Main

var engine: Engine?

/// Opens the sign-in page in the default browser; quits unless a sign-in run
/// is going in this process.
func openInBrowser(_ url: URL) {
  log("opening \(url.absoluteString)")
  NSWorkspace.shared.open(url)
  if engine == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) } }
}

let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn") }
// Before anything touches notifications: they throw outside an app bundle, and
// build.sh draws the icon with the bare binary.
if args.first == "make-icon" {
  guard args.count == 2 else { log("usage: wifi-portal-engine make-icon <out.png>"); exit(64) }
  exit(makeIcon(args[args.startIndex + 1]) ? 0 : 1)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let notifier = Notifier.shared
notifier.center.delegate = notifier
notifier.onClick = openInBrowser

switch args.first {
case "auto":
  let rest = args.dropFirst()
  let show = rest.contains("--show")
  var recipes = "[]"
  if let path = rest.first(where: { $0 != "--show" }), let data = FileManager.default.contents(atPath: path) {
    if (try? JSONSerialization.jsonObject(with: data)) is [Any] {
      recipes = String(decoding: data, as: UTF8.self)
    } else {
      log("ignoring \(path): not a JSON array")
    }
  }
  guard let jsURL = Bundle.main.url(forResource: "accept", withExtension: "js"),
        let acceptJS = try? String(contentsOf: jsURL, encoding: .utf8) else {
    log("accept.js is missing from \(Bundle.main.bundlePath)")
    exit(1)
  }
  notifier.center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
  let e = Engine(acceptJS: acceptJS, recipes: recipes, probe: defaultProbe, show: show)
  engine = e
  e.run()
case "allow-notifications":
  notifier.center.requestAuthorization(options: [.alert, .sound]) { granted, error in
    log(granted ? "notifications allowed" : "notifications not allowed\(error.map { ": \($0.localizedDescription)" } ?? "")")
    exit(granted ? 0 : 1)
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + 120) { log("no answer to the notification prompt"); exit(1) }
case nil:
  // A notification click arrives just after launch, with the sign-in page's
  // URL; opened some other way (Finder), open the probe URL, which the network
  // redirects to its sign-in page.
  DispatchQueue.main.asyncAfter(deadline: .now() + 2) { openInBrowser(defaultProbe) }
default:
  log("usage: wifi-portal-engine [auto [--show] [recipes.json] | allow-notifications | make-icon <out.png>]")
  exit(64)
}
app.run()
