#!/bin/bash
set -euxo pipefail
dnf install -y nginx
cat > /usr/share/nginx/html/index.html <<'HTML'
<!doctype html><html lang="en"><head><meta charset="utf-8"><title>CloudResilience</title></head><body><h1>CloudResilience Web Tier</h1><p>Served from an Auto Scaling instance in a private AWS subnet.</p></body></html>
HTML
echo "ok" > /usr/share/nginx/html/health
systemctl enable --now nginx
