
#!/usr/bin/env bash
set -Eeuo pipefail

# Required environment variables
: "${RENDER_API_KEY:?RENDER_API_KEY is required}"
: "${RENDER_SERVICE_ID:?RENDER_SERVICE_ID is required}"
: "${COMMIT_ID:?COMMIT_ID is required}"

API_BASE="https://api.render.com/v1"
POLL_INTERVAL="${POLL_INTERVAL:-15}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-40}"

echo "Triggering Render deployment for commit: ${COMMIT_ID}"

# Create a temporary file for the API response
response_file="$(mktemp)"
trap 'rm -f "$response_file"' EXIT

# Trigger deployment
http_status=$(curl --silent --show-error \
  --output "$response_file" \
  --write-out "%{http_code}" \
  --request POST \
  "${API_BASE}/services/${RENDER_SERVICE_ID}/deploys" \
  --header "Authorization: Bearer ${RENDER_API_KEY}" \
  --header "Content-Type: application/json" \
  --data "{\"commitId\":\"${COMMIT_ID}\"}")

# Accept successful Render API responses
if [[ "$http_status" != "200" && \
      "$http_status" != "201" && \
      "$http_status" != "202" ]]; then
  echo "ERROR: Render deployment request failed (HTTP ${http_status})."
  echo "Response:"
  cat "$response_file"
  exit 1
fi

# Extract deployment ID
deploy_id=$(python -c '
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
print(data.get("id", ""))
' "$response_file")

if [[ -z "$deploy_id" ]]; then
  echo "ERROR: Render did not return a deployment ID."
  exit 1
fi

echo "Deployment ID: ${deploy_id}"

# Poll deployment status
for ((attempt=1; attempt<=MAX_ATTEMPTS; attempt++)); do
  sleep "$POLL_INTERVAL"

  status_file="$(mktemp)"

  status_code=$(curl --silent --show-error \
    --output "$status_file" \
    --write-out "%{http_code}" \
    "${API_BASE}/services/${RENDER_SERVICE_ID}/deploys/${deploy_id}" \
    --header "Authorization: Bearer ${RENDER_API_KEY}")

  if [[ "$status_code" != "200" ]]; then
    echo "ERROR: Could not retrieve deployment status (HTTP ${status_code})."
    cat "$status_file"
    rm -f "$status_file"
    exit 1
  fi

  status=$(python -c '
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    data = json.load(f)
print(data.get("status", "unknown"))
' "$status_file")

  rm -f "$status_file"

  echo "Attempt ${attempt}/${MAX_ATTEMPTS}: ${status}"

  case "$status" in
    live)
      echo "SUCCESS: Render deployment is live."
      exit 0
      ;;
    build_failed|update_failed|pre_deploy_failed|canceled|deactivated)
      echo "ERROR: Render deployment ended with status: ${status}"
      exit 1
      ;;
  esac
done

echo "ERROR: Deployment did not become live within the polling limit."
exit 1
