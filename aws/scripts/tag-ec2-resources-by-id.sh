#!/usr/bin/env bash
# tag-ec2-resources-by-id.sh
# Apply standardized + layered tags to EC2-family resources by ID using `ec2 create-tags`.
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
# - Tag files are JSON **arrays** of {"Key","Value"} objects; later files override earlier ones.
# - Inline --tag takes a single JSON object: '{"Key":"...","Value":"..."}'.
#
# Usage:
#   ./tag-ec2-resources-by-id.sh \
#     --region <region> \
#     -f <tags.json> [-f <more.json> ...] \
#     [--profile <aws-profile>] \
#     [--name-tag <NAME>] \
#     [--tag '{"Key":"mow:owner","Value":"platform-team"}' ...] \
#     [--print-keys 1] \
#     -- <resource-id> [more-ids...]
#
# Examples:
#   export GIT_SHA=$(git rev-parse --short HEAD)
#   export APP_VERSION="backend@1.0.0"
#
#   # Dry run (default)
#   ./tag-ec2-resources-by-id.sh \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/stage.json \
#     --name-tag "mow-backend-django-stage" \
#     --print-keys 1 \
#     -- i-0123456789abcdef0
#
#   # Apply (set DRY_RUN=0)
#   DRY_RUN=0 ./tag-ec2-resources-by-id.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/prod.json \
#     --name-tag "mow-backend-django-prod" \
#     -- i-0123456789abcdef0 i-0fedcba9876543210
#
# Requirements:
#   - AWS CLI v2 authenticated (e.g., `aws sso login --profile <profile>`)
#   - jq installed

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  tag-ec2-resources-by-id.sh \
    --region <region> \
    -f <tags.json> [-f <more.json> ...] \
    [--profile <name>] \
    [--name-tag <NAME>] \
    [--tag '{"Key":"K","Value":"V"}' ...] \
    [--print-keys 1] \
    -- <resource-id> [more-ids...]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  -f <file>          Tags JSON array file (repeatable; order matters)
  --name-tag <name>  Value for the 'Name' tag
  --tag <json>       Inline tag object: {"Key":"K","Value":"V"} (repeatable; applied last)
  --print-keys 1     Print tag keys after resolution
  -h, --help         Show this help

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Apply tags
  GIT_SHA, APP_VERSION Optional; used in dynamic tags
USAGE
  exit 1
}

need jq
need aws

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
PRINT_KEYS="0"
declare -a FILES; FILES=()
declare -a RAW_TAGS_JSON; RAW_TAGS_JSON=()
NAME_TAG=""
DRY="${DRY_RUN:-1}"

# ---- Parse flags until '--'
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    PROFILE="${2-}"; shift 2 ;;
    --region)     REGION="${2-}"; shift 2 ;;
    -f)           FILES+=("${2-}"); shift 2 ;;
    --name-tag)   NAME_TAG="${2-}"; shift 2 ;;
    --tag)        RAW_TAGS_JSON+=("${2-}"); shift 2 ;;
    --print-keys) PRINT_KEYS="${2-1}"; shift 2 ;;
    -h|--help)    usage ;;
    --)           shift; break ;;
    *)            # reached positional args
                  break ;;
  esac
done

# Remaining args are resource IDs
RES_IDS=("$@")

# Validation
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; usage; }
[[ ${#RES_IDS[@]} -gt 0 ]] || { echo "❌ Provide at least one EC2 resource ID after '--'."; usage; }

# Dynamic tags
: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u -Iseconds)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

echo "🔖 Preparing EC2 tags"
echo "  • profile:   ${PROFILE:-<default>}"
echo "  • region:    $REGION"
[[ -n "$NAME_TAG" ]] && echo "  • name tag:  $NAME_TAG"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to apply."
echo "  • tag layers:"
for f in "${FILES[@]}"; do echo "     - $f"; done

# --- Build final tag array
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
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

echo "🧩 Layering tag files (later overrides earlier):"
for f in "${FILES[@]}"; do merge_array_file "$f"; done

append_kv "mow:git-sha"     "$GIT_SHA"
append_kv "mow:version"     "$APP_VERSION"
append_kv "mow:managed-by"  "$MANAGED_BY"
append_kv "mow:tagged-at"   "$TAGGED_AT"
[[ -n "$NAME_TAG" ]] && append_kv "Name" "$NAME_TAG"

if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    append_kv "${kv%%$'\t'*}" "${kv#*$'\t'}"
  done
fi

TAG_COUNT="$(jq 'length' "$FINAL_JSON")"
if (( TAG_COUNT > 50 )); then
  echo "⚠️  $TAG_COUNT tags resolved (AWS per-resource limit is ~50). Consider trimming."
fi

echo "🧾 Resolved final tag set:"
jq . "$FINAL_JSON"
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Tag keys:"; jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '; }

echo "🎯 Target EC2 resources (${#RES_IDS[@]}):"
printf '  • %s\n' "${RES_IDS[@]}"

# --- Build AWS command arrays (with/without profile)
if [[ -n "$PROFILE" ]]; then
  CREATE_TAGS_CMD=(aws --profile "$PROFILE" ec2 create-tags --region "$REGION" --resources "${RES_IDS[@]}" --tags "file://$FINAL_JSON")
else
  CREATE_TAGS_CMD=(aws ec2 create-tags --region "$REGION" --resources "${RES_IDS[@]}" --tags "file://$FINAL_JSON")
fi

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  printf '    %q ' "${CREATE_TAGS_CMD[@]}"; echo
  exit 0
fi

echo "🚀 Applying tags via EC2 create-tags..."
set +e
"${CREATE_TAGS_CMD[@]}"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to apply tags (exit $STATUS)."
  exit $STATUS
fi

echo "✅ Tags applied to ${#RES_IDS[@]} resource(s)."
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Applied tag keys:"; jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '; }
