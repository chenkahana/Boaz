#!/usr/bin/env python3
"""Throwaway: serves three neutral demo pages over HTTPS for App Store captures (https://demo.page/)."""
import http.server, ssl, sys

PAGES = {
    "/": ("Trailhead Journal", "#1f6f5c", "A slow walk up the valley",
          "Notes from three days above the tree line: wet boots, long light, and a thermos that never quite stays hot."),
    "/studio": ("Studio Notes", "#7a3e9d", "Making room for quiet work",
          "A small ceramics studio, one window, and a shelf of unfinished bowls. What we learned this winter."),
    "/kitchen": ("Kitchen Table", "#b5532a", "Soup for a grey week",
          "Roasted squash, a little ginger, plenty of bread. Twenty minutes of work and a pot that does the rest."),
}

def page(path):
    title, color, head, lead = PAGES.get(path, PAGES["/"])
    paras = "".join(
        f"<p>{t}</p>" for t in [
            lead,
            "Morning came slowly. The valley filled with a pale light and the stream below sounded closer than it was.",
            "By noon the path turned to stone. We stopped often, mostly to look back at how far the day had already gone.",
            "Nothing here is urgent. That was the point, and it took most of the first day to believe it.",
        ])
    return f"""<!doctype html><html><head><meta charset=utf-8>
<meta name=viewport content='width=device-width,initial-scale=1'><title>{title}</title>
<meta name=theme-color content='{color}'>
<style>body{{margin:0;font:19px/1.55 -apple-system,Helvetica,sans-serif;color:#1b1b1b;background:#fbfaf7}}
header{{background:{color};color:#fff;padding:64px 28px 36px}}h1{{margin:0;font-size:34px;line-height:1.15}}
small{{opacity:.85;letter-spacing:.08em;text-transform:uppercase;font-size:13px}}
main{{padding:8px 28px 80px}}p{{margin:22px 0}}</style></head>
<body><header><small>{title}</small><h1>{head}</h1></header><main>{paras}</main></body></html>""".encode()

class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = page(self.path.split("?")[0])
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass

ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(sys.argv[1], sys.argv[2])
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 443), H)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
