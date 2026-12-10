#!/bin/bash
set -euo pipefail
mkdir -p /opt/cloudresilience
cat > /opt/cloudresilience/server.py <<'PY'
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import socket

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            content_type = "application/json"
            body = json.dumps({"status": "ok", "instance": socket.gethostname()}).encode()
        elif self.path == "/":
            content_type = "text/html; charset=utf-8"
            body = b"<html><body><h1>CloudResilience</h1><p>Multi-AZ AWS web tier is healthy.</p><p>Try /health</p></body></html>"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
PY
cat > /etc/systemd/system/cloudresilience.service <<'UNIT'
[Unit]
Description=CloudResilience demo web application
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=/usr/bin/python3 /opt/cloudresilience/server.py
Restart=always
RestartSec=3
User=nobody
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now cloudresilience.service
