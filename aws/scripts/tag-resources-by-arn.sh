#!/usr/bin/env bash
# tag-resources-by-arn.sh
# Apply standardized + layered tags to arbitrary AWS resources by *ARN* using Resource Groups Tagging API (RGTA).
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
# - Tag files may be:
#     • JSON ARRAY of {"Key","Value"} objects  (preferred; reuse with EC2/SSM taggers)
#     • JSON MAP   of "Key": "Value"
# - Files are merged with last-write-wins semantics. Dynamic tags are appended last and override all.
#
# Usage:
#   ./tag-resources-by-arn.sh \
#     --region <region> \
#     -f <tags.json> [-f <more.json> ...] \
#     [--profile <aws-profile>] \
#     [--name-tag <NAME>] \
#     [--tag '{"Key":"mow:owner","Value":"platform-team"}' ...] \
#     [--print-keys 1] \
#     -- <arn> [more-arns...]
#
# Examples:
#   export GIT_SHA=$(git rev-parse --short HEAD)
#   export APP_VERSION="backend@1.0.0"
#
#   # Dry run (default)
#   ./tag-resources-by-arn.sh \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/stage.json \
#     --name-tag "mow-django-stage-web-1" \
#     --print-keys 1 \
#     -- arn:aws:ssm:us-east-1:123456789012:parameter/mow/backend/postgres/stage/POSTGRES_DB
#
#   # Apply (set DRY_RUN=0)
#   DRY_RUN=0 ./tag-resources-by-arn.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/prod.json \
#     --name-tag "mow-django-prod-web-1" \
#     --tag '{"Key":"mow:owner","Value":"platform-team"}' \
#     -- arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123
#
# Requirements:
#   - AWS CLI v2 authenticated (e.g., aws sso login --profile <profile>)
#   - jq installed

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  tag-resources-by-arn.sh \
    --region <region> \
    -f <tags.json> [-f <more.json> ...] \
    [--profile <name>] \
    [--name-tag <NAME>] \
    [--tag '{"Key":"K","Value":"V"}' ...] \
    [--print-keys 1] \
    -- <arn> [more-arns...]

Options:
  --profile <name>    AWS CLI profile (default: $AWS_PROFILE)
  --region <region>   AWS region (required)
  -f <file>           Tags file (ARRAY[{Key,Value}] or MAP{"Key":"Value"}) (repeatable; order matters)
  --name-tag <value>  Value for the 'Name' tag
  --tag <json>        Inline tag object: {"Key":"K","Value":"V"} (repeatable; applied last)
  --print-keys 1      Print tag keys after resolution
  -h, --help          Show this help

Env:
  DRY_RUN=1 (default) Preview only
  DRY_RUN=0           Apply
  GIT_SHA, APP_VERSION Optional dynamic tag values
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
    *)            # positional (ARN) without '--'
                  break ;;
  esac
done

# Remaining args are ARNs
ARNS=("$@")

# Validation
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; usage; }
[[ ${#ARNS[@]}  -gt 0 ]] || { echo "❌ Provide at least one resource ARN after '--'."; usage; }

# Dynamic tags
: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u -Iseconds)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

echo "🔖 Preparing RGTA tags"
echo "  • profile:   ${PROFILE:-<default>}"
echo "  • region:    $REGION"
[[ -n "$NAME_TAG" ]] && echo "  • name tag:  $NAME_TAG"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to apply."
echo "  • tag layers (array/map):"
for f in "${FILES[@]}"; do echo "     - $f"; done

# --- Build final tag MAP (key->value)
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
FINAL_MAP="$TMP_DIR/final.map.json"
printf '{}' > "$FINAL_MAP"

merge_file_as_map() {
  local file="$1"
  [[ -f "$file" ]] || { echo "❌ tags file not found: $file"; exit 1; }
  jq -s '
    def to_map:
      if type=="array" then
        if all(.[]?; (type=="object") and has("Key") and has("Value")) then
          map({key:.Key, value:.Value}) | from_entries
        else
          error("Array must contain {Key,Value} objects")
        end
      elif type=="object" then
        .
      else
        error("Tags file must be array or object")
      end;
    (.[0]) * (.[1] | to_map)
  ' "$FINAL_MAP" "$file" > "$FINAL_MAP.tmp" && mv "$FINAL_MAP.tmp" "$FINAL_MAP"
}
set_kv() {
  local k="$1" v="$2"
  jq --arg k "$k" --arg v "$v" '. + {($k): $v}' "$FINAL_MAP" > "$FINAL_MAP.tmp" && mv "$FINAL_MAP.tmp" "$FINAL_MAP"
}
extract_kv_from_json() {
  local json="$1"
  echo "$json" | jq -e 'type=="object" and (.Key|type=="string") and (.Value|type=="string")' >/dev/null 2>&1 \
    || { echo "❌ --tag must be: {\"Key\":\"...\",\"Value\":\"...\"}"; return 1; }
  printf "%s\t%s" "$(echo "$json" | jq -r '.Key')" "$(echo "$json" | jq -r '.Value')"
}

echo "🧩 Layering tag files (last write wins):"
for f in "${FILES[@]}"; do merge_file_as_map "$f"; done

# Dynamic tags last
set_kv "mow:git-sha"     "$GIT_SHA"
set_kv "mow:version"     "$APP_VERSION"
set_kv "mow:managed-by"  "$MANAGED_BY"
set_kv "mow:tagged-at"   "$TAGGED_AT"
[[ -n "$NAME_TAG" ]] && set_kv "Name" "$NAME_TAG"

# Inline overrides
if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    set_kv "${kv%%$'\t'*}" "${kv#*$'\t'}"
  done
fi

TAG_COUNT="$(jq 'length' "$FINAL_MAP")"
if (( TAG_COUNT > 50 )); then
  echo "⚠️  $TAG_COUNT tags resolved (AWS per-resource limit is ~50). Consider trimming."
fi

echo "🧾 Resolved final tag MAP:"
jq . "$FINAL_MAP"
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Tag keys:"; jq -r 'keys[]' "$FINAL_MAP" | nl -w2 -s'. '; }

echo "🎯 Target ARNs (${#ARNS[@]}):"
for a in "${ARNS[@]}"; do
  if [[ "$a" != arn:* ]]; then
    echo "  • $a  ⚠️ not an ARN"
  else
    echo "  • $a"
  fi
done

# --- Build AWS command arrays (with/without profile)
if [[ -n "$PROFILE" ]]; then
  RGTA_CMD=(aws --profile "$PROFILE" resourcegroupstaggingapi tag-resources --region "$REGION" --resource-arn-list "${ARNS[@]}" --tags "file://$FINAL_MAP")
else
  RGTA_CMD=(aws resourcegroupstaggingapi tag-resources --region "$REGION" --resource-arn-list "${ARNS[@]}" --tags "file://$FINAL_MAP")
fi

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  printf '    %q ' "${RGTA_CMD[@]}"; echo
  exit 0
fi

echo "🚀 Applying tags via Resource Groups Tagging API..."
set +e
"${RGTA_CMD[@]}"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to apply tags (exit $STATUS)."
  exit $STATUS
fi

echo "✅ Tags applied to ${#ARNS[@]} ARN(s)."
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Applied tag keys:"; jq -r 'keys[]' "$FINAL_MAP" | nl -w2 -s'. '; }
