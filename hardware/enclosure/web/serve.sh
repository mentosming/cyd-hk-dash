#!/bin/sh
# 由 enclosure 目錄開 server (令網頁攞到 ../<name>.scad)。加 no-cache 令改完即刻見。
DIR="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8777}"
cd "$DIR" || exit 1
echo "外殼編輯器 → http://localhost:$PORT/web/"
exec python3 - "$PORT" <<'PY'
import sys, http.server, socketserver
class H(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.wasm':'application/wasm'}
    def end_headers(self):
        self.send_header('Cache-Control','no-store, max-age=0')
        super().end_headers()
socketserver.TCPServer.allow_reuse_address=True
with socketserver.TCPServer(("127.0.0.1", int(sys.argv[1])), H) as h:
    h.serve_forever()
PY
