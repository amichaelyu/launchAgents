"""Fake captive portal for testing wifi-portal.

Serves one page from test/pages and redirects the probe URL to it until
something signs in. Records every other request, so the test can see what was
submitted: which boxes were ticked, which button was pressed, whether it went
to /decline, /pay or /too-early.
  uv run --no-project test/portal_server.py <page> <port>
GET /events returns {"authorized": ..., "events": [...]} as JSON.

Signing in: any path ending in /grant (or nodogsplash's /nodogsplash_auth/),
unless a field that must be filled in (voucher, username, room...) came empty.
Some pages follow a real product's flow, handled below: OPNsense's API,
openNDS's preauth pages and MikroTik's /login.

Pages: test/pages/<page>.html. Its portal path (where the probe redirects) is
/portal unless the page says otherwise in a "<!-- portal-path: /x -->" comment.
Sub-pages, frames and assets live in test/pages/parts/ and are served at
/parts/...; "{{PORT}}" in any HTML is replaced with the port.
"""
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

PAGES = Path(__file__).resolve().parent / "pages"
SUCCESS = b"<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>"
GRANT_SUFFIXES = ("/grant", "/nodogsplash_auth/")
MUST_FILL = {"auth_voucher", "auth_user", "username", "room", "last_name", "voucher"}
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".mp4": "video/mp4"}

page, port = sys.argv[1], int(sys.argv[2])
page_file = PAGES / f"{page}.html"
m = re.search(r"<!--\s*portal-path:\s*(\S+)\s*-->", page_file.read_text())
portal_path = m.group(1) if m else "/portal"
state = {"authorized": False, "events": []}


def html_of(path):
    return path.read_text().replace("{{PORT}}", str(port)).encode()


class Portal(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def reply(self, code, body=b"", ctype="text/html; charset=utf-8", location=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if location:
            self.send_header("Location", location)
        self.end_headers()
        self.wfile.write(body)

    def json(self, obj):
        return self.reply(200, json.dumps(obj).encode(), "application/json")

    def note(self, msg):
        return f"<!DOCTYPE html><html><body><h1>{msg}</h1></body></html>".encode()

    def grant(self, params):
        empty = sorted(k for k in MUST_FILL if k in params and not params[k].strip())
        if empty:
            state["events"].append({"method": "-", "path": "REJECTED", "params": {"empty": ",".join(empty)}})
            return self.reply(200, self.note(f"Sign-in failed: {', '.join(empty)} missing"))
        state["authorized"] = True
        return self.reply(200, self.note("You're connected"))

    def handle_any(self):
        url = urlsplit(self.path)
        length = int(self.headers.get("Content-Length") or 0)
        form = self.rfile.read(length).decode() if length else ""
        # keep_blank_values: an empty voucher field must show up as empty.
        query = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}
        params = {**query, **{k: v[0] for k, v in parse_qs(form, keep_blank_values=True).items()}}
        path = url.path

        if path == "/hotspot-detect.html":
            if state["authorized"]:
                return self.reply(200, SUCCESS)
            return self.reply(302, location=f"{portal_path}?mac=aa:bb:cc:dd:ee:ff&ip=10.0.0.23")
        if path == "/events":
            return self.json(state)
        if path == "/favicon.ico":
            return self.reply(404)
        if path.startswith("/parts/"):
            f = PAGES / path.lstrip("/")
            if not f.is_file():
                return self.reply(404)
            if f.suffix == ".mp4":
                return self.video(f)
            if f.suffix == ".html":
                state["events"].append({"method": self.command, "path": path, "params": params})
                return self.reply(200, html_of(f))
            return self.reply(200, f.read_bytes(), TYPES.get(f.suffix, "application/octet-stream"))

        state["events"].append({"method": self.command, "path": path, "params": params})

        # OPNsense: the page asks for its status, then signs in through the API.
        if path == "/api/captiveportal/access/status/":
            return self.json({"clientState": "AUTHORIZED" if state["authorized"] else "NOT_AUTHORIZED", "authType": "none"})
        if path == "/api/captiveportal/access/logon/":
            state["authorized"] = True
            return self.json({"clientState": "AUTHORIZED"})
        # openNDS click-to-continue: terms page, thank-you page, then landing (signed in).
        if path == "/opennds_preauth/":
            if params.get("terms") == "yes":
                return self.reply(200, html_of(PAGES / "parts/opennds-terms.html"))
            if params.get("continue") == "clicked" and params.get("landing") == "yes":
                state["authorized"] = True
                return self.reply(200, html_of(PAGES / "parts/opennds-landing.html"))
            if params.get("continue") == "clicked":
                return self.reply(200, html_of(PAGES / "parts/opennds-thankyou.html"))
            return self.reply(200, html_of(page_file))
        # MikroTik: a free-trial login is username T-<mac>; anything else needs a real account.
        if path == "/login" and portal_path == "/login":
            user = params.get("username")
            if user is None:
                return self.reply(200, html_of(page_file))
            if user.startswith("T-"):
                state["authorized"] = True
                return self.reply(200, self.note("You are logged in (free trial)"))
            state["events"].append({"method": "-", "path": "REJECTED", "params": {"username": user}})
            return self.reply(200, html_of(page_file).replace(b"$(error)", b"invalid username or password"))

        if path.endswith(GRANT_SUFFIXES):
            return self.grant(params)
        if path == portal_path:
            return self.reply(200, html_of(page_file))
        return self.reply(200, self.note(f"{path}: nothing to see here"))

    def video(self, path):
        data = path.read_bytes()
        rng = self.headers.get("Range", "")
        if not rng.startswith("bytes="):
            return self.reply(200, data, "video/mp4")
        start, _, end = rng[6:].partition("-")
        start, end = int(start or 0), int(end) if end else len(data) - 1
        chunk = data[start : end + 1]
        self.send_response(206)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Range", f"bytes {start}-{start + len(chunk) - 1}/{len(data)}")
        self.send_header("Content-Length", str(len(chunk)))
        self.end_headers()
        self.wfile.write(chunk)

    do_GET = do_POST = handle_any


ThreadingHTTPServer(("127.0.0.1", port), Portal).serve_forever()
