#!/usr/bin/env bash
set -euo pipefail

# One-time transition for the existing AJIN ON systemd/Caddy installation.
test "$(id -u)" = 0
deploy_root=/opt/ajin-on/cd
test -f "$deploy_root/external-database"
test -f "$deploy_root/activate-existing.pending"
curl --fail --silent --max-time 10 http://127.0.0.1:8088/healthz > /dev/null
backup_dir="$deploy_root/backups/before-cd"
install -d -m 700 "$backup_dir"
test -s "$backup_dir/database.dump"
test -s "$backup_dir/storage.tar.gz"
test -s "$backup_dir/Caddyfile"

python3 - <<'PY'
from pathlib import Path

source = Path('/etc/caddy/Caddyfile')
current = source.read_text()
old = '''\thandle /api/* {
\t\treverse_proxy 127.0.0.1:8080 {
\t\t\theader_up X-Forwarded-For {client_ip}
\t\t}
\t}
\thandle {
\t\troot * /var/www/ajin-on
\t\t@assets path /assets/*
\t\theader @assets Cache-Control "public, max-age=31536000, immutable"
\t\ttry_files {path} {path}/index.html /index.html
\t\tfile_server
\t}'''
new = '''\treverse_proxy 127.0.0.1:8088 {
\t\theader_up X-Forwarded-For {client_ip}
\t}'''
if current.count(old) == 1:
    candidate = current.replace(old, new)
elif current.count(new) == 1:
    candidate = current
else:
    raise SystemExit('Existing Caddy routes changed; leaving the live config intact')
Path('/etc/caddy/Caddyfile.cd-candidate').write_text(candidate)
PY
/usr/local/bin/caddy validate --config /etc/caddy/Caddyfile.cd-candidate --adapter caddyfile
install -o root -g caddy -m 640 /etc/caddy/Caddyfile.cd-candidate /etc/caddy/Caddyfile
if ! /usr/local/bin/caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile; then
  install -o root -g caddy -m 640 "$backup_dir/Caddyfile" /etc/caddy/Caddyfile
  /usr/local/bin/caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
  exit 1
fi
systemctl disable --now ajin-on-api.service
mv "$deploy_root/activate-existing.pending" "$deploy_root/activate-existing.completed"
echo 'Existing HTTPS/authentication preserved; Compose now serves web and API.'
