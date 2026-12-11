#!/bin/bash
# Puts OpenMausBot in your Firebase project: builds the image with Cloud Build, and runs it on a Compute Engine VM with
# HTTPS (Caddy) and Google sign-in through Firebase Auth, where only OWNER_EMAIL gets in.
# Run it again to update: it rebuilds the image and restarts the server, keeping your data.
#
#   PROJECT_ID=my-firebase-project OWNER_EMAIL=me@gmail.com ./deploy/firebase/deploy.sh
#
# Optional: REGION (southamerica-east1), ZONE (${REGION}-b), MACHINE_TYPE (e2-standard-2), DISK_GB (50),
# DOMAIN (a name whose A record points at the VM's address; else <address>.sslip.io), FIREBASE_API_KEY (else read from
# the project's Firebase web app, which is created if there is none), SKIP_BUILD=1 (reuse the last image).
set -euo pipefail

: "${PROJECT_ID:?set PROJECT_ID to your Firebase project ID}"
: "${OWNER_EMAIL:?set OWNER_EMAIL to the Google account that may sign in}"
REGION="${REGION:-southamerica-east1}"
ZONE="${ZONE:-${REGION}-b}"
MACHINE_TYPE="${MACHINE_TYPE:-e2-standard-2}"
DISK_GB="${DISK_GB:-50}"
NAME=openmausbot
SA="$NAME-vm@$PROJECT_ID.iam.gserviceaccount.com"
IMAGE="$REGION-docker.pkg.dev/$PROJECT_ID/$NAME/server"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OWNER_EMAIL="$(printf '%s' "$OWNER_EMAIL" | tr '[:upper:]' '[:lower:]')"

say() { printf '\n==> %s\n' "$*"; }
gc() { gcloud --project "$PROJECT_ID" --quiet "$@"; }
api() { # method url [json body]
  curl -sS -X "$1" "$2" -H "Authorization: Bearer $(gcloud auth print-access-token)" -H "x-goog-user-project: $PROJECT_ID" \
    -H 'content-type: application/json' ${3:+--data "$3"}
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

say "Turning on the APIs"
gc services enable compute.googleapis.com artifactregistry.googleapis.com cloudbuild.googleapis.com \
  identitytoolkit.googleapis.com firebase.googleapis.com iam.googleapis.com

say "Artifact Registry"
gc artifacts repositories describe "$NAME" --location "$REGION" >/dev/null 2>&1 \
  || gc artifacts repositories create "$NAME" --location "$REGION" --repository-format docker

if [ "${SKIP_BUILD:-}" != 1 ]; then
  say "Building the image with Cloud Build (about 15 minutes)"
  (cd "$ROOT" && gc builds submit . --config deploy/firebase/cloudbuild.yaml \
    --ignore-file deploy/firebase/build.gcloudignore --substitutions "_IMAGE=$IMAGE")
fi

say "The VM's service account"
gc iam service-accounts describe "$SA" >/dev/null 2>&1 \
  || gc iam service-accounts create "$NAME-vm" --display-name "OpenMausBot VM"
gc artifacts repositories add-iam-policy-binding "$NAME" --location "$REGION" \
  --member "serviceAccount:$SA" --role roles/artifactregistry.reader >/dev/null
for role in roles/logging.logWriter roles/monitoring.metricWriter; do
  gc projects add-iam-policy-binding "$PROJECT_ID" --member "serviceAccount:$SA" --role "$role" --condition None >/dev/null
done

say "Static address and firewall"
gc compute addresses describe "$NAME-ip" --region "$REGION" >/dev/null 2>&1 \
  || gc compute addresses create "$NAME-ip" --region "$REGION"
IP="$(gc compute addresses describe "$NAME-ip" --region "$REGION" --format 'value(address)')"
DOMAIN="${DOMAIN:-${IP//./-}.sslip.io}"
gc compute firewall-rules describe "$NAME-web" >/dev/null 2>&1 \
  || gc compute firewall-rules create "$NAME-web" --allow tcp:80,tcp:443 --target-tags "$NAME" --description "OpenMausBot HTTPS"

say "Firebase web app"
FIREBASE=https://firebase.googleapis.com/v1beta1
if [ -z "${FIREBASE_API_KEY:-}" ]; then
  APP_ID="$(api GET "$FIREBASE/projects/$PROJECT_ID/webApps" | json '(d.get("apps") or [{}])[0].get("appId","")')"
  if [ -z "$APP_ID" ]; then
    op="$(api POST "$FIREBASE/projects/$PROJECT_ID/webApps" '{"displayName":"OpenMausBot"}' | json 'd.get("name","")')"
    [ -n "$op" ] || { echo "Could not create a Firebase web app. Is $PROJECT_ID a Firebase project? Add Firebase to it at console.firebase.google.com." >&2; exit 1; }
    for _ in $(seq 1 30); do
      APP_ID="$(api GET "$FIREBASE/$op" | json '(d.get("response") or {}).get("appId","")')"
      [ -n "$APP_ID" ] && break
      sleep 2
    done
  fi
  FIREBASE_API_KEY="$(api GET "$FIREBASE/projects/$PROJECT_ID/webApps/$APP_ID/config" | json 'd["apiKey"]')"
fi

say "Firebase Auth: Google provider and authorized domain $DOMAIN"
IDT=https://identitytoolkit.googleapis.com/admin/v2/projects/$PROJECT_ID
config="$(api GET "$IDT/config")"
if ! printf '%s' "$config" | json '"authorizedDomains" in d' 2>/dev/null | grep -q True; then
  echo "Firebase Authentication is not set up yet. Open console.firebase.google.com → $PROJECT_ID → Authentication → Get started, enable Google, then run this again." >&2
  exit 1
fi
domains="$(printf '%s' "$config" | DOMAIN="$DOMAIN" python3 -c 'import json,os,sys; d=json.load(sys.stdin)["authorizedDomains"]; n=os.environ["DOMAIN"]; print(json.dumps({"authorizedDomains": d if n in d else d+[n]}))')"
api PATCH "$IDT/config?updateMask=authorizedDomains" "$domains" >/dev/null
google="$(api GET "$IDT/defaultSupportedIdpConfigs/google.com" | json 'd.get("enabled", False)' 2>/dev/null || true)"
[ "$google" = True ] || echo "WARNING: the Google provider is off. Turn it on in Firebase console → Authentication → Sign-in method → Google." >&2

say "The VM"
metadata="omb-image=$IMAGE,omb-domain=$DOMAIN,omb-owner-email=$OWNER_EMAIL,omb-firebase-project=$PROJECT_ID,omb-firebase-api-key=$FIREBASE_API_KEY"
files="startup-script=$HERE/startup.sh,omb-compose=$HERE/compose.yaml,omb-caddyfile=$ROOT/deploy/Caddyfile"
if gc compute instances describe "$NAME" --zone "$ZONE" >/dev/null 2>&1; then
  gc compute instances add-metadata "$NAME" --zone "$ZONE" --metadata "$metadata" --metadata-from-file "$files"
  gc compute ssh "$NAME" --zone "$ZONE" --command 'sudo google_metadata_script_runner startup'
else
  gc compute instances create "$NAME" --zone "$ZONE" --machine-type "$MACHINE_TYPE" \
    --image-family ubuntu-2404-lts-amd64 --image-project ubuntu-os-cloud \
    --boot-disk-size "${DISK_GB}GB" --boot-disk-type pd-balanced \
    --address "$IP" --tags "$NAME" --service-account "$SA" --scopes cloud-platform \
    --metadata "$metadata" --metadata-from-file "$files"
  gc compute resource-policies describe "$NAME-daily" --region "$REGION" >/dev/null 2>&1 \
    || gc compute resource-policies create snapshot-schedule "$NAME-daily" --region "$REGION" \
      --daily-schedule --start-time 06:00 --max-retention-days 7 --on-source-disk-delete keep-auto-snapshots
  gc compute disks add-resource-policies "$NAME" --zone "$ZONE" --resource-policies "$NAME-daily"
fi

say "Waiting for https://$DOMAIN"
for _ in $(seq 1 90); do
  if curl -sf "https://$DOMAIN/api/health" | grep -q openmausbot; then
    printf '\nOpenMausBot is up: https://%s\nSign in with Google as %s.\n' "$DOMAIN" "$OWNER_EMAIL"
    exit 0
  fi
  sleep 10
done
echo "https://$DOMAIN did not answer yet. Look at the VM: gcloud compute ssh $NAME --zone $ZONE --project $PROJECT_ID -- sudo docker compose -f /opt/openmausbot/compose.yaml logs" >&2
exit 1
