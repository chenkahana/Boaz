from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sys

class Probe(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/probe":
            content = b'''<title>Boaz cold-start proof</title><h1>Boaz is usable</h1>
            <p>Local browser navigation succeeded.</p>
            <script>requestAnimationFrame(() => requestAnimationFrame(() => fetch('/painted', {cache:'no-store'})))</script>'''
        else:
            content = b'OK'
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)
        if self.path == "/probe":
            Path(sys.argv[1]).touch()
        if self.path == "/painted":
            Path(sys.argv[1] + "-painted").touch()

HTTPServer(("127.0.0.1", 18762), Probe).serve_forever()
