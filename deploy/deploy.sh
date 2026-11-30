#!/usr/bin/env bash
set -euo pipefail

# Run from the uploaded release directory; secrets exist only on the server.
release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
deploy_root=/opt/ajin-on/cd
exec 9>"$deploy_root/deploy.lock"
flock -n 9 || { echo 'Another deployment is running' >&2; exit 1; }
docker_cmd=(docker)
if [[ -f "$deploy_root/external-database" ]]; then
  docker_cmd=(sudo -n docker)
fi
if [[ -n "${1:-}" ]]; then
  export DOCKER_CONFIG="$release_dir/.registry"
  install -d -m 700 "$DOCKER_CONFIG"
  docker_cmd+=(--config "$DOCKER_CONFIG")
  cleanup_registry() {
    "${docker_cmd[@]}" logout ghcr.io > /dev/null 2>&1 || true
    rm -f "$DOCKER_CONFIG/config.json"
    rmdir "$DOCKER_CONFIG" || true
  }
  trap cleanup_registry EXIT
  "${docker_cmd[@]}" login ghcr.io -u "$1" --password-stdin
fi
test -f "$deploy_root/.env"
test -f "$release_dir/images.env"
compose_file=compose.yaml
if [[ -f "$deploy_root/external-database" ]]; then
  compose_file=compose.ec2.yaml
fi
compose=("${docker_cmd[@]}" compose --project-name ajin-on --env-file "$deploy_root/.env" --env-file "$release_dir/images.env" -f "$release_dir/$compose_file")
"${compose[@]}" config --quiet
"${compose[@]}" pull
if ! "${compose[@]}" up -d --wait --wait-timeout 240; then
  "${compose[@]}" ps >&2
  echo 'Deployment failed. Inspect container logs on the server; the successful-release marker was preserved.' >&2
  exit 1
fi
if [[ -f "$deploy_root/activate-existing.pending" ]]; then
  sudo -n bash "$release_dir/activate-existing.sh"
fi
ln -sfn "$release_dir" "$deploy_root/current.next"
mv -Tf "$deploy_root/current.next" "$deploy_root/current"
echo "Deployment healthy: $release_dir"
