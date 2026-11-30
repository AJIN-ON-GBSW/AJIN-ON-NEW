#!/usr/bin/env bash
set -euo pipefail
umask 077

# One-time preparation; run as root on the existing Amazon Linux 2023 server.
test "$(id -u)" = 0
test "$(uname -m)" = x86_64
test -f /etc/ajin-on/api.env
test -d /srv/ajin-on/storage
test -f /etc/caddy/Caddyfile
docker inspect ajin-on-postgres > /dev/null
deploy_root=/opt/ajin-on/cd
install -d -o ec2-user -g ec2-user -m 750 "$deploy_root" "$deploy_root/releases"
task_tmp=$(mktemp -d)
api_stopped=0
cleanup() {
  if [[ "$api_stopped" = 1 ]]; then
    systemctl start ajin-on-api.service
  fi
  rm -f "$task_tmp/docker-compose-linux-x86_64" "$task_tmp/docker-compose-linux-x86_64.sha256"
  rmdir "$task_tmp"
}
trap cleanup EXIT

if ! docker compose version > /dev/null 2>&1; then
  compose_url=https://github.com/docker/compose/releases/download/v5.6.0
  curl --fail --location --proto '=https' --tlsv1.2 "$compose_url/docker-compose-linux-x86_64" -o "$task_tmp/docker-compose-linux-x86_64"
  curl --fail --location --proto '=https' --tlsv1.2 "$compose_url/docker-compose-linux-x86_64.sha256" -o "$task_tmp/docker-compose-linux-x86_64.sha256"
  (cd "$task_tmp" && sha256sum --check docker-compose-linux-x86_64.sha256)
  install -d -m 755 /usr/local/lib/docker/cli-plugins
  install -m 755 "$task_tmp/docker-compose-linux-x86_64" /usr/local/lib/docker/cli-plugins/docker-compose
fi
docker compose version

if ! docker network inspect ajin-on-database > /dev/null 2>&1; then
  docker network create ajin-on-database
fi
if ! docker network inspect ajin-on-database --format '{{range .Containers}}{{println .Name}}{{end}}' | grep -qxF ajin-on-postgres; then
  docker network connect --alias postgres ajin-on-database ajin-on-postgres
fi

python3 - <<'PY'
import os
import pwd
import shlex
from pathlib import Path

target = Path('/opt/ajin-on/cd/.env')
if not target.exists():
    original = {}
    for line in Path('/etc/ajin-on/api.env').read_text().splitlines():
        tokens = shlex.split(line, comments=True)
        if tokens:
            key, value = tokens[0].split('=', 1)
            original[key] = value
    if original['DATABASE_USERNAME'] != 'ajin_on':
        raise SystemExit('Unexpected database user; refusing to change settings')
    storage = Path('/srv/ajin-on/storage').stat()
    config = {
        'POSTGRES_PASSWORD': original['DATABASE_PASSWORD'],
        'DATABASE_USERNAME': original['DATABASE_USERNAME'],
        'DATABASE_NETWORK': 'ajin-on-database',
        'ALLOWED_ORIGINS': original['ALLOWED_ORIGINS'],
        'EXISTING_STORAGE_ROOT': '/srv/ajin-on/storage',
        'APP_UID': str(storage.st_uid),
        'APP_GID': str(storage.st_gid),
        'WEB_PORT': '8088',
    }
    config.update({k: v for k, v in original.items() if k.startswith('AJIN_AI_API_')})
    def quote(value):
        return "'" + value.replace('\\', '\\\\').replace("'", "\\'") + "'"
    with target.open('x') as stream:
        stream.write(''.join(f'{key}={quote(value)}\n' for key, value in config.items()))
    account = pwd.getpwnam('ec2-user')
    os.chown(target, account.pw_uid, account.pw_gid)
    target.chmod(0o600)
print('Server environment prepared without exporting existing credentials.')
PY

backup_dir="$deploy_root/backups/before-cd"
install -d -m 700 "$deploy_root/backups" "$backup_dir"
if [[ ! -f "$backup_dir/complete" ]]; then
  systemctl stop ajin-on-api.service
  api_stopped=1
  docker exec ajin-on-postgres pg_dump -U ajin_on -d ajin_on --format=custom > "$backup_dir/database.dump"
  tar -C /srv/ajin-on -czf "$backup_dir/storage.tar.gz" storage
  cp -p /etc/caddy/Caddyfile "$backup_dir/Caddyfile"
  chmod 600 "$backup_dir/Caddyfile"
  docker exec ajin-on-postgres psql -U ajin_on -d ajin_on -Atc "SELECT page,revision,md5(state::text) FROM page_state ORDER BY page" > "$backup_dir/page-state.before"
  docker exec ajin-on-postgres psql -U ajin_on -d ajin_on -Atc "SELECT id,sha256,size FROM documents ORDER BY id" > "$backup_dir/documents.before"
  test -s "$backup_dir/database.dump"
  test -s "$backup_dir/storage.tar.gz"
  touch "$backup_dir/complete"
  systemctl start ajin-on-api.service
  api_stopped=0
fi
touch "$deploy_root/external-database"
if [[ ! -f "$deploy_root/activate-existing.completed" ]]; then
  touch "$deploy_root/activate-existing.pending"
fi
echo 'Existing EC2 prepared; database, uploads and HTTPS remain on the existing service until CD activation.'
