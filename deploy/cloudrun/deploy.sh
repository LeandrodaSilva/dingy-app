#!/bin/sh
# Builds the image on Cloud Build and deploys it to Cloud Run. Settings come from deploy/cloudrun/.env (see README.md).
set -eu
cd "$(dirname "$0")/../.."
[ -f deploy/cloudrun/.env ] && . deploy/cloudrun/.env

: "${GCP_PROJECT:?set GCP_PROJECT in deploy/cloudrun/.env}"
: "${OMB_SIGNIN_EMAILS:?set OMB_SIGNIN_EMAILS in deploy/cloudrun/.env}"
: "${OMB_FIREBASE_API_KEY:?set OMB_FIREBASE_API_KEY in deploy/cloudrun/.env}"
if [ -n "${OMB_FIREBASE_HOSTING_SITE:-}" ]; then
  case "$OMB_FIREBASE_HOSTING_SITE" in *[!a-z0-9-]*) echo "Invalid FIREBASE_HOSTING_SITE" >&2; exit 1 ;; esac
fi
REGION=${GCP_REGION:-us-central1}
SERVICE=${OMB_SERVICE:-omb}
# In the service's region: Cloud Storage FUSE across regions is slow and its traffic is billed.
BUCKET=${OMB_STATE_BUCKET:-$GCP_PROJECT-omb-state-$REGION}
REPO=${OMB_REGISTRY:-omb}
IMAGE="$REGION-docker.pkg.dev/$GCP_PROJECT/$REPO/omb:$(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo -dirty)"

gcloud config set project "$GCP_PROJECT" >/dev/null

if [ "${1:-}" = "--setup" ]; then
  gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com cloudscheduler.googleapis.com
  gcloud artifacts repositories describe "$REPO" --location "$REGION" >/dev/null 2>&1 \
    || gcloud artifacts repositories create "$REPO" --repository-format docker --location "$REGION"
  gcloud storage buckets describe "gs://$BUCKET" >/dev/null 2>&1 \
    || gcloud storage buckets create "gs://$BUCKET" --location "$REGION" --uniform-bucket-level-access --public-access-prevention
  exit 0
fi

gcloud builds submit --config deploy/cloudrun/cloudbuild.yaml --substitutions "_IMAGE=$IMAGE" .

# The public address goes in with the same deploy, so a redeploy starts one revision, not two (a first deploy learns it
# only afterwards). Two revisions running at once both write to the bucket.
URL=$(gcloud run services describe "$SERVICE" --region "$REGION" --format 'value(status.url)' 2>/dev/null || true)

# One instance at most: SQLite has one writer. Scales to zero when idle. CPU stays on while an instance lives, so a
# bot's turn or a routine keeps running between requests.
gcloud run deploy "$SERVICE" \
  --image "$IMAGE" --region "$REGION" \
  --execution-environment gen2 \
  --min-instances 0 --max-instances 1 \
  --cpu "${OMB_CPU:-1}" --memory "${OMB_MEMORY:-2Gi}" --no-cpu-throttling \
  --timeout 3600 --session-affinity --concurrency 200 \
  --port 8080 --allow-unauthenticated \
  --add-volume "name=state,type=cloud-storage,bucket=$BUCKET,mount-options=uid=1001;gid=1001;implicit-dirs" \
  --add-volume-mount "volume=state,mount-path=/mnt/state" \
  --set-env-vars "^|^OMB_STATE_DIR=/mnt/state|OMB_SIGNIN_EMAILS=$OMB_SIGNIN_EMAILS|OMB_FIREBASE_API_KEY=$OMB_FIREBASE_API_KEY|OMB_FIREBASE_PROJECT_ID=${OMB_FIREBASE_PROJECT_ID:-$GCP_PROJECT}${OMB_FIREBASE_HOSTING_SITE:+|OMB_FIREBASE_HOSTING_SITE=$OMB_FIREBASE_HOSTING_SITE}|OMB_SERVER_NAME=${OMB_SERVER_NAME:-MausBot}${URL:+|OMB_PUBLIC_URL=$URL|OMB_WEBHOOK_PUBLIC_URL=$URL}"

if [ -z "$URL" ]; then
  URL=$(gcloud run services describe "$SERVICE" --region "$REGION" --format 'value(status.url)')
  gcloud run services update "$SERVICE" --region "$REGION" --update-env-vars "OMB_PUBLIC_URL=$URL,OMB_WEBHOOK_PUBLIC_URL=$URL" >/dev/null
fi

# Wakes the service on a schedule so routines run while nobody uses it.
SCHEDULE=${OMB_WAKE_SCHEDULE:-*/30 * * * *}
if gcloud scheduler jobs describe "$SERVICE-wake" --location "$REGION" >/dev/null 2>&1; then
  gcloud scheduler jobs update http "$SERVICE-wake" --location "$REGION" --schedule "$SCHEDULE" --uri "$URL/api/health" --http-method GET >/dev/null
else
  gcloud scheduler jobs create http "$SERVICE-wake" --location "$REGION" --schedule "$SCHEDULE" --uri "$URL/api/health" --http-method GET >/dev/null
fi

echo "deployed: $URL"
