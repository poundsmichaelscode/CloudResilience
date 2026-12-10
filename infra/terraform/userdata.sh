#!/bin/bash
set -euxo pipefail
cat > /opt/cloudresilience.py <<'PY'
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import socket

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            payload = {"status": "ok"}
        elif self.path == "/":
            payload = {"application": "CloudResilience", "status": "running", "host": socket.gethostname()}
        else:
            self.send_error(404)
            return
        body = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
PY
cat > /etc/systemd/system/cloudresilience.service <<'UNIT'
[Unit]
Description=CloudResilience Demo Web Server
After=network.target
[Service]
ExecStart=/usr/bin/python3 /opt/cloudresilience.py
Restart=always
RestartSec=3
User=nobody
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now cloudresilience.service
