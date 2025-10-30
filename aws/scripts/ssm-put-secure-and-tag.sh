#!/usr/bin/env bash
# ssm-put-secure-and-tag.sh
# Create/update an encrypted SSM Parameter (type=SecureString) **and then tag it** in one pass.
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
# - Default KMS key is alias/aws/ssm unless overridden with --key-id.
# - Tag files are JSON **arrays** of {"Key","Value"} objects.
# - Inline --tag takes a single JSON object: '{"Key":"...","Value":"..."}'.
#
# Usage:
#   ./ssm-put-secure-and-tag.sh \
#     --region <region> \
#     --param-name <ssm-path> \
#     --value <value> \
#     -f <tags.json> [-f <more.json> ...] \
#     [--profile <aws-profile>] \
#     [--key-id <kms-key-id-or-alias>] \
#     [--name-tag <NAME_TAG>] \
#     [--tag '{"Key":"K","Value":"V"}' ...] \
#     [--print-keys 1] \
#     [--overwrite 1|0]
#
# Examples:
#   # Dry run
#   ./ssm-put-secure-and-tag.sh \
#     --region us-east-1 \
#     --param-name /mow/backend/postgres/stage/POSTGRES_PASSWORD \
#     --value REDACTED \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name-tag "mow-backend-postgres-stage" \
#     --print-keys 1
#
#   # Apply with custom KMS key
#   DRY_RUN=0 ./ssm-put-secure-and-tag.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     --param-name /mow/backend/postgres/stage/POSTGRES_PASSWORD \
#     --value "s3cr3t!" \
#     --key-id alias/myapp/ssm \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name-tag "mow-backend-postgres-stage"
#
# Env:
#   AWS_PROFILE            Default profile if --profile omitted
#   DRY_RUN=1 (default)    Preview only
#   DRY_RUN=0              Apply (put + tag)

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-put-secure-and-tag.sh \
    --region <region> \
    --param-name <ssm-path> \
    --value <value> \
    -f <tags.json> [-f <more.json> ...] \
    [--profile <name>] \
    [--key-id <id>] \
    [--name-tag <NAME_TAG>] \
    [--tag '{"Key":"K","Value":"V"}' ...] \
    [--print-keys 1] \
    [--overwrite 1|0]

Options:
  --profile <name>        AWS CLI profile (default: $AWS_PROFILE)
  --region <region>       AWS region (required)
  --param-name <path>     Full SSM parameter name (required)
  --value <value>         Parameter value (required)
  --key-id <id>           KMS key id or alias (default: alias/aws/ssm)
  -f <file>               Tags JSON array file (repeatable)
  --name-tag <value>      Value for the 'Name' tag
  --tag <json>            Inline tag object: {"Key":"K","Value":"V"} (repeatable)
  --print-keys 1          Print tag keys after resolution
  --overwrite 1|0         Overwrite if exists (default: 1)
  -h, --help              Show this help

Env:
  DRY_RUN=1 (default)     Preview only
  DRY_RUN=0               Perform write + tag
USAGE
  exit 1
}

need aws
need jq

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
PARAM_NAME=""
PARAM_VALUE=""
KEY_ID="alias/aws/ssm"
OVERWRITE="1"
PRINT_KEYS="0"
declare -a FILES; FILES=()
declare -a RAW_TAGS_JSON; RAW_TAGS_JSON=()
NAME_TAG=""
DRY="${DRY_RUN:-1}"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)     PROFILE="${2-}"; shift 2 ;;
    --region)      REGION="${2-}"; shift 2 ;;
    --param-name)  PARAM_NAME="${2-}"; shift 2 ;;
    --value)       PARAM_VALUE="${2-}"; shift 2 ;;
    --key-id)      KEY_ID="${2-}"; shift 2 ;;
    -f)            FILES+=("${2-}"); shift 2 ;;
    --name-tag)    NAME_TAG="${2-}"; shift 2 ;;
    --tag)         RAW_TAGS_JSON+=("${2-}"); shift 2 ;;
    --print-keys)  PRINT_KEYS="${2-1}"; shift 2 ;;
    --overwrite)   OVERWRITE="${2-}"; shift 2 ;;
    -h|--help)     usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

# Validation
[[ -n "$REGION"      ]] || { echo "❌ --region is required."; usage; }
[[ -n "$PARAM_NAME"  ]] || { echo "❌ --param-name is required."; usage; }
[[ -n "$PARAM_VALUE" ]] || { echo "❌ --value is required."; usage; }
[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; usage; }
[[ "$PARAM_NAME" != /* ]] && echo "⚠️  Parameter names usually start with '/' (got: $PARAM_NAME)"

# Dynamic tags & metadata
TAGGED_AT="$(date -u -Iseconds)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

echo "🧩 SSM put-parameter (SecureString) + tag"
echo "  • profile:     ${PROFILE:-<default>}"
echo "  • region:      $REGION"
echo "  • param name:  $PARAM_NAME"
echo "  • value:       (redacted) length=${#PARAM_VALUE}"
echo "  • key-id:      $KEY_ID"
echo "  • overwrite:   $OVERWRITE"
[[ -n "$NAME_TAG" ]] && echo "  • name tag:    $NAME_TAG"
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
    || { echo "❌ tags file must be a JSON ARRAY of {"Key","Value"} objects: '"$file"'"; exit 1; }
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

echo "🧮 Building tag set..."
# precedence: defaults < files (-f) < inline --tag < --name-tag

# 1) Defaults (lowest precedence)
append_kv "mow:managed-by"  "$MANAGED_BY"
append_kv "mow:tagged-at"   "$TAGGED_AT"

# 2) Tag files (-f) override defaults
for f in "${FILES[@]}"; do merge_array_file "$f"; done

# 3) Inline --tag overrides files
if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    append_kv "${kv%%$'\t'*}" "${kv#*$'\t'}"
  done
fi

# 4) --name-tag wins last
[[ -n "$NAME_TAG" ]] && append_kv "Name" "$NAME_TAG"

echo "🧾 Resolved tags:"
jq . "$FINAL_JSON"
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Tag keys:"; jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '; }

echo "🎯 Target parameter: $PARAM_NAME"

# --- Build AWS command arrays (with/without profile)
PUT_CMD=(aws ssm put-parameter --name "$PARAM_NAME" --type "SecureString" --value "$PARAM_VALUE" --key-id "$KEY_ID")
[[ "$OVERWRITE" == "1" ]] && PUT_CMD+=(--overwrite)
PUT_CMD+=(--region "$REGION")
[[ -n "$PROFILE" ]] && PUT_CMD=(aws --profile "$PROFILE" ssm put-parameter --name "$PARAM_NAME" --type "SecureString" --value "$PARAM_VALUE" --key-id "$KEY_ID" $( [[ "$OVERWRITE" == "1" ]] && echo --overwrite ) --region "$REGION")

TAG_CMD=(aws ssm add-tags-to-resource --resource-type "Parameter" --resource-id "$PARAM_NAME" --tags "file://$FINAL_JSON" --region "$REGION")
[[ -n "$PROFILE" ]] && TAG_CMD=(aws --profile "$PROFILE" ssm add-tags-to-resource --resource-type "Parameter" --resource-id "$PARAM_NAME" --tags "file://$FINAL_JSON" --region "$REGION")

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  PREVIEW_PUT=(aws ssm put-parameter --name "$PARAM_NAME" --type "SecureString" --value "******" --key-id "$KEY_ID")
  [[ "$OVERWRITE" == "1" ]] && PREVIEW_PUT+=(--overwrite)
  PREVIEW_PUT+=(--region "$REGION")
  [[ -n "$PROFILE" ]] && PREVIEW_PUT=(aws --profile "$PROFILE" ssm put-parameter --name "$PARAM_NAME" --type "SecureString" --value "******" --key-id "$KEY_ID" $( [[ "$OVERWRITE" == "1" ]] && echo --overwrite ) --region "$REGION")
  printf '    %q ' "${PREVIEW_PUT[@]}"; echo
  printf '    %q ' "${TAG_CMD[@]}"; echo
  exit 0
fi

echo "🚀 Writing secure parameter..."
set +e
"${PUT_CMD[@]}"
PUT_STATUS=$?
set -e
[[ $PUT_STATUS -eq 0 ]] || { echo "❌ put-parameter failed ($PUT_STATUS)"; exit $PUT_STATUS; }

echo "🏷️  Applying tags..."
set +e
"${TAG_CMD[@]}"
TAG_STATUS=$?
set -e
[[ $TAG_STATUS -eq 0 ]] || { echo "❌ tagging failed ($TAG_STATUS)"; exit $TAG_STATUS; }

echo "✅ Done: put + tagged $PARAM_NAME (SecureString, key-id=$KEY_ID, overwrite=$OVERWRITE)"
