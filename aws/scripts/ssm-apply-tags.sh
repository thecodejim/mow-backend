#!/usr/bin/env bash
# ssm-apply-tags.sh
# Apply standardized + layered tags to AWS Systems Manager (SSM) resources by *name/ID*
# using the SSM `add-tags-to-resource` API.
#
# Layering model (docker-compose style):
#   - Provide one or more tag files with -f <file> ... in order.
#   - Each file is a JSON ARRAY of {"Key":"...","Value":"..."}.
#   - Later files override earlier ones on duplicate Key ("last write wins").
#   - After files are merged, dynamic/custom tags are appended last and override all.
#
# Usage:
#   ./ssm-apply-tags.sh <aws-profile> <region> \
#     -f aws/tags/backend/base.json [-f aws/tags/backend/postgres.json] ... \
#     [--name <NAME>] \
#     [--tag '{"Key":"mow:owner","Value":"platform-team"}' ...] \
#     [--resource-type Parameter] \
#     [--print-keys] \
#     -- <resource-id> [more-ids...]
#
# Examples:
#   export GIT_SHA=$(git rev-parse --short HEAD)
#   export APP_VERSION="backend@2025.10.0"
#
#   # Dry run (default) – preview what WOULD be applied:
#   ./ssm-apply-tags.sh admin-cli-sso us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name "mow-3-0-backend-postgres-stage" \
#     --print-keys \
#     -- /mow_3_0/backend/postgres/stage/POSTGRES_DB
#
#   # Apply (set DRY_RUN=0):
#   DRY_RUN=0 ./ssm-apply-tags.sh admin-cli-sso us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/prod.json \
#     --name "mow-3-0-backend-postgres-prod" \
#     --print-keys \
#     -- /mow_3_0/backend/postgres/prod/POSTGRES_DB
#
# Requirements:
#   - AWS CLI v2 authenticated (aws sso login --profile <profile>)
#   - jq installed
#
# Notes:
#   - Default --resource-type is "Parameter". Other valid SSM types include Document, MaintenanceWindow, PatchBaseline, etc.
#   - For Parameters, resource-id is the parameter *name* (e.g., /path/to/param), not an ARN.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> <region> -f <tags.json> [-f <more.json> ...] [--name <NAME>] [--tag '{\"Key\":\"K\",\"Value\":\"V\"}' ...] [--resource-type Parameter] [--print-keys] -- <resource-id> [more-ids...]"
  exit 1
fi

need() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "❌ $1 is required but not installed. Please install it and retry."
    exit 1
  fi
}
need jq
need aws

PROFILE="$1"
REGION="$2"
shift 2

DRY="${DRY_RUN:-1}"
declare -a FILES=()
declare -a RAW_TAGS_JSON=()   # may remain empty
NAME_TAG=""
PRINT_KEYS="false"
RESOURCE_TYPE="Parameter"     # default for SSM Parameter Store

# -------- Parse flags until '--'
while (( "$#" )); do
  case "${1:-}" in
    -f)
      [[ -n "${2:-}" ]] || { echo "❌ -f requires a filename"; exit 1; }
      FILES+=("$2"); shift 2;;
    --tag)
      [[ -n "${2:-}" ]] || { echo "❌ --tag requires JSON like '{\"Key\":\"K\",\"Value\":\"V\"}'"; exit 1; }
      RAW_TAGS_JSON+=("$2"); shift 2;;
    --name)
      [[ -n "${2:-}" ]] || { echo "❌ --name requires a value"; exit 1; }
      NAME_TAG="$2"; shift 2;;
    --resource-type)
      [[ -n "${2:-}" ]] || { echo "❌ --resource-type requires a value (e.g., Parameter)"; exit 1; }
      RESOURCE_TYPE="$2"; shift 2;;
    --print-keys)
      PRINT_KEYS="true"; shift;;
    --)
      shift; break;;
    -*)
      echo "❌ Unknown option: $1"; exit 1;;
    *)
      break;;
  esac
done

[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>. Files are layered in the order given."; exit 1; }
[[ $# -gt 0 ]] || { echo "❌ Provide at least one SSM resource identifier after '--' (e.g., a Parameter name starting with /)."; exit 1; }

RES_IDS=("$@")

# -------- Dynamic tags (always appended last)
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

# Merge helper: array + array -> dedupe by Key (last write wins)
merge_array_file() {
  local file="$1"
  [[ -f "$file" ]] || { echo "❌ tags file not found: $file"; exit 1; }
  # Validate it's an array of objects with Key/Value
  if ! jq -e 'type=="array" and all(.[]?; (type=="object") and has("Key") and has("Value"))' "$file" >/dev/null 2>&1; then
    echo "❌ tags file must be a JSON ARRAY of {\"Key\",\"Value\"} objects: $file"
    exit 1
  fi
  jq -s '
    (.[0] + .[1])
    | group_by(.Key)
    | map(last)
  ' "$FINAL_JSON" "$file" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}

# Append/override single KV
append_kv() {
  local k="$1" v="$2"
  jq --arg k "$k" --arg v "$v" \
     -s '.[0] + [{"Key":$k,"Value":$v}] | group_by(.Key) | map(last)' \
     "$FINAL_JSON" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}

# Validate --tag JSON and extract KV
extract_kv_from_json() {
  local json="$1"
  echo "$json" | jq -e 'type=="object" and (.Key|type=="string") and (.Value|type=="string")' >/dev/null 2>&1 \
    || { echo "❌ --tag must be a JSON object with string fields: {\"Key\":\"...\",\"Value\":\"...\"}"; return 1; }
  printf "%s\t%s" "$(echo "$json" | jq -r '.Key')" "$(echo "$json" | jq -r '.Value')"
}

echo "🔖 Preparing SSM tags using profile: $PROFILE, region: $REGION, resource-type: $RESOURCE_TYPE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): no changes will be made. Set DRY_RUN=0 to apply."

# 1) Layer all -f files in order
echo "🧩 Layering tag files (later overrides earlier):"
for f in "${FILES[@]}"; do
  echo "  • $f"
  merge_array_file "$f"
done

# 2) Inject standard dynamic tags (always last)
append_kv "mow:git-sha" "$GIT_SHA"
append_kv "mow:version" "$APP_VERSION"
append_kv "mow:managed-by" "$MANAGED_BY"
append_kv "mow:tagged-at" "$TAGGED_AT"

# Optional Name
if [[ -n "$NAME_TAG" ]]; then
  append_kv "Name" "$NAME_TAG"
fi

# 3) Apply repeatable --tag '<JSON>' overrides, in order given
if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    key="${kv%%$'\t'*}"
    val="${kv#*$'\t'}"
    [[ -n "$key" ]] || { echo "❌ --tag with empty Key is not allowed"; exit 1; }
    append_kv "$key" "$val"
  done
fi

TAG_COUNT="$(jq 'length' "$FINAL_JSON")"
if (( TAG_COUNT > 50 )); then
  echo "⚠️  $TAG_COUNT tags resolved (AWS per-resource limit is ~50). Consider trimming."
fi

echo "🧾 Resolved final tag set:"
jq . "$FINAL_JSON"

# Print keys (for CI logs / auditing)
if [[ "$PRINT_KEYS" == "true" ]]; then
  if [[ "$DRY" != "0" ]]; then
    echo "📝 DRY RUN — would apply the following tag keys (order after merge):"
  else
    echo "📝 Applied tag keys:"
  fi
  jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '
fi

echo "🎯 Target SSM resources (${#RES_IDS[@]}):"
for id in "${RES_IDS[@]}"; do
  # For Parameters, names typically start with '/'
  if [[ "$RESOURCE_TYPE" == "Parameter" && "$id" != /* ]]; then
    echo "  • $id  ⚠️ expected a Parameter name starting with '/'"
  else
    echo "  • $id"
  fi
done

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY_RUN=1: would apply the above tags to the listed SSM resources."
  rm -rf "$TMP_DIR"
  exit 0
fi

echo "🚀 Applying tags via SSM add-tags-to-resource..."
APPLIED=0
FAILED=0
for id in "${RES_IDS[@]}"; do
  echo "  ➤ tagging ($RESOURCE_TYPE): $id"
  set +e
  aws ssm add-tags-to-resource \
    --profile "$PROFILE" \
    --region "$REGION" \
    --resource-type "$RESOURCE_TYPE" \
    --resource-id "$id" \
    --tags "file://$FINAL_JSON"
  STATUS=$?
  set -e
  if [[ $STATUS -eq 0 ]]; then
    APPLIED=$((APPLIED + 1))
  else
    echo "  ⚠️  Failed to tag: $id (exit $STATUS)"
    FAILED=$((FAILED + 1))
  fi
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: attempted %d resource(s): %d applied, %d failed.\n" "${#RES_IDS[@]}" "$APPLIED" "$FAILED"
if [[ "$PRINT_KEYS" == "true" ]]; then
  echo "📝 Applied tag keys (confirmation):"
  jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '
fi

rm -rf "$TMP_DIR"
