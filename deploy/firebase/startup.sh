#!/bin/bash
# The VM's startup script: runs as root at every boot, and again whenever deploy.sh updates the server.
# Everything it needs comes from the instance's metadata, which deploy.sh sets.
set -euo pipefail

METADATA=http://metadata.google.internal/computeMetadata/v1
attr() { curl -sf -H 'Metadata-Flavor: Google' "$METADATA/instance/attributes/$1"; }

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y docker.io docker-compose-v2
  systemctl enable --now docker
fi

dir=/opt/openmausbot
mkdir -p "$dir"
cd "$dir"
attr omb-compose > compose.yaml
attr omb-caddyfile > Caddyfile

image="$(attr omb-image)"
umask 077
cat > .env <<ENV
DOMAIN=$(attr omb-domain)
OMB_IMAGE=$image:latest
OMB_FIREBASE_PROJECT_ID=$(attr omb-firebase-project)
OMB_FIREBASE_API_KEY=$(attr omb-firebase-api-key)
OMB_FIREBASE_AUTH_DOMAIN=$(attr omb-firebase-auth-domain || true)
OMB_SIGNIN_EMAILS=$(attr omb-owner-email)
ENV
umask 022

registry="${image%%/*}"
pull() { # as the VM's own service account, whose access to Artifact Registry can take a minute to apply after creation
  curl -sf -H 'Metadata-Flavor: Google' "$METADATA/instance/service-accounts/default/token" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["access_token"])' \
    | docker login -u oauth2accesstoken --password-stdin "https://$registry" && docker compose pull
}
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  pull && break
  [ "$attempt" = 10 ] && exit 1
  sleep 20
done
docker compose up -d --remove-orphans
docker image prune -f
