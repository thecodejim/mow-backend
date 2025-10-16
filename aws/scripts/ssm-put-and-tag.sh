#!/usr/bin/env bash
# ssm-put-and-tag.sh
# Create/update a plain-text SSM Parameter (type=String) **and then tag it** in one pass.
# DRY_RUN=1 (default) previews; DRY_RUN=0 performs both the put and the tagging.
#
# Usage:
#   ./ssm-put-and-tag.sh <aws-profile> <region> <name> <value> \
#     -f <tags.json> [-f <more.json> ...] \
#     [--name <NAME_TAG>] \
#     [--tag '{"Key":"K","Value":"V"}' ...] \
#     [--print-keys]
#
# Examples:
#   # Dry run
#   ./ssm-put-and-tag.sh admin-cli-sso us-east-1 \
#     /mow_3_0/backend/postgres/stage/POSTGRES_USER mow \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name "mow-3-0-backend-postgres-stage" \
#     --print-keys
#
#   # Apply (set DRY_RUN=0)
#   DRY_RUN=0 ./ssm-put-and-tag.sh admin-cli-sso us-east-1 \
#     /mow_3_0/backend/postgres/stage/POSTGRES_USER mow \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name "mow-3-0-backend-postgres-stage" \
#     --print-keys
#
# Notes:
#   - Tag files are JSON **arrays** of {"Key","Value"} objects (same as EC2/SSM tag scripts).
#   - Inline --tag takes a single JSON object: '{"Key":"...","Value":"..."}'.

set -euo pipefail

if [[ $# -lt 4 ]]; then
  echo "Usage: $0 <aws-profile> <region> <name> <value> -f <tags.json> [-f <more.json> ...] [--name <NAME_TAG>] [--tag '{\"Key\":\"K\",\"Value\":\"V\"}' ...] [--print-keys]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

PROFILE="$1"; REGION="$2"; PARAM_NAME="$3"; PARAM_VALUE="$4"
shift 4

DRY="${DRY_RUN:-1}"
declare -a FILES=()
declare -a RAW_TAGS_JSON=()
NAME_TAG=""
PRINT_KEYS="false"

# Parse tagging options
while (( "$#" )); do
  case "${1:-}" in
    -f) [[ -n "${2:-}" ]] || { echo "❌ -f requires a filename"; exit 1; }; FILES+=("$2"); shift 2;;
    --tag) [[ -n "${2:-}" ]] || { echo "❌ --tag requires JSON like '{\"Key\":\"K\",\"Value\":\"V\"}'"; exit 1; }; RAW_TAGS_JSON+=("$2"); shift 2;;
    --name) [[ -n "${2:-}" ]] || { echo "❌ --name requires a value"; exit 1; }; NAME_TAG="$2"; shift 2;;
    --print-keys) PRINT_KEYS="true"; shift;;
    -*) echo "❌ Unknown option: $1"; exit 1;;
    *) echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; exit 1; }

# Dynamic tags
: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

TMP_DIR="$(mktemp -d)"
FINAL_JSON="$TMP_DIR/final.tags.array.json"
printf '[]' > "$FINAL_JSON"

merge_array_file() {
  local file="$1"
  [[ -f "$file" ]] || { echo "❌ tags file not found: $file"; exit 1; }
  jq -e 'type=="array" and all(.[]?; (type=="object") and has("Key") and has("Value"))' "$file" >/dev/null 2>&1 \
    || { echo "❌ tags file must be a JSON ARRAY of {\"Key\",\"Value\"} objects: $file"; exit 1; }
  jq -s '(.[0] + .[1]) | group_by(.Key) | map(last)' "$FINAL_JSON" "$file" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}
append_kv() {
  local k="$1" v="$2"
  jq --arg k "$k" --arg v "$v" -s '.[0] + [{"Key":$k,"Value":$v}] | group_by(.Key) | map(last)' "$FINAL_JSON" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}
extract_kv_from_json() {
  local json="$1"
  echo "$json" | jq -e 'type=="object" and (.Key|type=="string") and (.Value|type=="string")' >/dev/null 2>&1 \
    || { echo "❌ --tag must be: {\"Key\":\"...\",\"Value\":\"...\"}"; return 1; }
  printf "%s\t%s" "$(echo "$json" | jq -r '.Key')" "$(echo "$json" | jq -r '.Value')"
}

echo "🧩 SSM put-parameter (String) + tag (profile: $PROFILE, region: $REGION)"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: will NOT write/tag. Set DRY_RUN=0 to apply."

[[ -z "$PARAM_NAME" ]] && { echo "❌ name cannot be empty"; exit 1; }
[[ "$PARAM_NAME" != /* ]] && echo "⚠️ Parameter names typically start with '/' (got: $PARAM_NAME)"

# Build final tag array
echo "🧮 Building tag set..."
for f in "${FILES[@]}"; do
  echo "  • layer: $f"
  merge_array_file "$f"
done
append_kv "mow:git-sha" "$GIT_SHA"
append_kv "mow:version" "$APP_VERSION"
append_kv "mow:managed-by" "$MANAGED_BY"
append_kv "mow:tagged-at" "$TAGGED_AT"
[[ -n "$NAME_TAG" ]] && append_kv "Name" "$NAME_TAG"

if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    append_kv "${kv%%$'\t'*}" "${kv#*$'\t'}"
  done
fi

echo "🧾 Resolved tags:"
jq . "$FINAL_JSON"

if [[ "$PRINT_KEYS" == "true" ]]; then
  echo "📝 Tag keys:"
  jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '
fi

echo "🎯 Target parameter:"
echo "  • $PARAM_NAME"
echo "📝 Put request: type=String, overwrite=on, value length=${#PARAM_VALUE}"

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  echo "    aws ssm put-parameter --name \"$PARAM_NAME\" --type \"String\" --value \"******\" --overwrite --profile \"$PROFILE\" --region \"$REGION\""
  echo "    aws ssm add-tags-to-resource --resource-type Parameter --resource-id \"$PARAM_NAME\" --tags file://$FINAL_JSON --profile \"$PROFILE\" --region \"$REGION\""
  rm -rf "$TMP_DIR"; exit 0
fi

echo "🚀 Writing parameter..."
set +e
aws ssm put-parameter --name "$PARAM_NAME" --type "String" --value "$PARAM_VALUE" --overwrite --profile "$PROFILE" --region "$REGION"
PUT_STATUS=$?
set -e
[[ $PUT_STATUS -eq 0 ]] || { echo "❌ put-parameter failed ($PUT_STATUS)"; rm -rf "$TMP_DIR"; exit $PUT_STATUS; }

echo "🏷️  Applying tags..."
set +e
aws ssm add-tags-to-resource --resource-type "Parameter" --resource-id "$PARAM_NAME" --tags "file://$FINAL_JSON" --profile "$PROFILE" --region "$REGION"
TAG_STATUS=$?
set -e
[[ $TAG_STATUS -eq 0 ]] || { echo "❌ tagging failed ($TAG_STATUS)"; rm -rf "$TMP_DIR"; exit $TAG_STATUS; }

echo "✅ Done: put + tagged $PARAM_NAME"
rm -rf "$TMP_DIR"
