#!/usr/bin/env bash
# tag-resources-by-arn.sh
# Apply standardized + layered tags to arbitrary AWS resources by *ARN* using RGTA.
#
# Layering model (docker-compose style):
#   - Provide one or more tag files with -f <file> ... in order.
#   - Each file can be EITHER:
#       • a JSON ARRAY of {"Key":"...","Value":"..."}  (preferred; reuse same files as EC2/SSM)
#       • a JSON OBJECT map of "Key": "Value" pairs
#   - Files are normalized to a MAP internally; later files override earlier keys (last write wins).
#   - After files are merged, dynamic/custom tags are appended last and override all.
#
# Usage:
#   ./tag-resources-by-arn.sh <aws-profile> <region> \
#     -f aws/tags/backend/base.json [-f aws/tags/backend/django.json] [-f aws/tags/backend/prod.json] \
#     [--name <NAME>] \
#     [--tag '{"Key":"mow:owner","Value":"platform-team"}' ...] \
#     [--print-keys] \
#     -- <arn> [more-arns...]
#
# Examples:
#   export GIT_SHA=$(git rev-parse --short HEAD)
#   export APP_VERSION="backend@2025.10.0"
#
#   # Dry run (default) – preview what WOULD be applied:
#   ./tag-resources-by-arn.sh admin-cli-sso us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/stage.json \
#     --name "mow-django-stage-web-1" \
#     --print-keys \
#     -- arn:aws:ssm:us-east-1:123456789012:parameter/mow_3_0/backend/postgres/stage/POSTGRES_DB
#
#   # Apply (set DRY_RUN=0):
#   DRY_RUN=0 ./tag-resources-by-arn.sh admin-cli-sso us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/django.json \
#     -f aws/tags/backend/prod.json \
#     --name "mow-django-prod-web-1" \
#     --tag '{"Key":"mow:owner","Value":"platform-team"}' \
#     --print-keys \
#     -- arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123
#
# Requirements:
#   - AWS CLI v2 authenticated (aws sso login --profile <profile>)
#   - jq installed
#
# Notes:
#   - Input files (-f) may be ARRAY or MAP; arrays are auto-converted to a map internally via jq.
#   - Inline overrides use JSON objects: --tag '{"Key":"...","Value":"..."}'

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> <region> -f <tags.json> [-f <more.json> ...] [--name <NAME>] [--tag '{\"Key\":\"K\",\"Value\":\"V\"}' ...] [--print-keys] -- <arn> [more-arns...]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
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

[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; exit 1; }
[[ $# -gt 0 ]] || { echo "❌ Provide at least one resource ARN after '--'."; exit 1; }

ARNS=("$@")

: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

TMP_DIR="$(mktemp -d)"
FINAL_MAP="$TMP_DIR/final.map.json"
printf '{}' > "$FINAL_MAP"

# Merge helper: normalize each -f file to a MAP, then merge with last-write-wins
# Accepts either ARRAY[{Key,Value}] or MAP{"Key":"Value"}
merge_file_as_map() {
  local file="$1"
  [[ -f "$file" ]] || { echo "❌ tags file not found: $file"; exit 1; }
  # Use jq -s to read [CURRENT_MAP, INCOMING_JSON] and normalize incoming with to_map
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

# Set/override a single Key:Value in the MAP
set_kv() {
  local k="$1" v="$2"
  jq --arg k "$k" --arg v "$v" '. + {($k): $v}' "$FINAL_MAP" > "$FINAL_MAP.tmp" && mv "$FINAL_MAP.tmp" "$FINAL_MAP"
}

# Validate a --tag JSON and extract KV
extract_kv_from_json() {
  local json="$1"
  echo "$json" | jq -e 'type=="object" and (.Key|type=="string") and (.Value|type=="string")' >/dev/null 2>&1 \
    || { echo "❌ --tag must be: {\"Key\":\"...\",\"Value\":\"...\"}"; return 1; }
  printf "%s\t%s" "$(echo "$json" | jq -r '.Key')" "$(echo "$json" | jq -r '.Value')"
}

echo "🔖 Preparing tags for ARNs using profile: $PROFILE, region: $REGION"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): no changes will be made. Set DRY_RUN=0 to apply."

echo "🧩 Layering tag files (arrays or maps; later overrides earlier):"
for f in "${FILES[@]}"; do
  echo "  • $f"
  merge_file_as_map "$f"
done

# Dynamic tags last
set_kv "mow:git-sha" "$GIT_SHA"
set_kv "mow:version" "$APP_VERSION"
set_kv "mow:managed-by" "$MANAGED_BY"
set_kv "mow:tagged-at" "$TAGGED_AT"
[[ -n "$NAME_TAG" ]] && set_kv "Name" "$NAME_TAG"

# Inline overrides (JSON objects)
if (( ${#RAW_TAGS_JSON[@]} > 0 )); then
  for raw in "${RAW_TAGS_JSON[@]}"; do
    kv="$(extract_kv_from_json "$raw")" || exit 1
    key="${kv%%$'\t'*}"; val="${kv#*$'\t'}"
    [[ -n "$key" ]] || { echo "❌ --tag with empty Key is not allowed"; exit 1; }
    set_kv "$key" "$val"
  done
fi

TAG_COUNT="$(jq 'length' "$FINAL_MAP")"
(( TAG_COUNT > 50 )) && echo "⚠️  $TAG_COUNT tags resolved (AWS per-resource limit ~50). Consider trimming."

echo "🧾 Resolved final tag MAP:"
jq . "$FINAL_MAP"

if [[ "$PRINT_KEYS" == "true" ]]; then
  if [[ "$DRY" != "0" ]]; then
    echo "📝 DRY RUN — would apply the following tag keys (after merge):"
  else
    echo "📝 Applied tag keys:"
  fi
  jq -r 'keys[]' "$FINAL_MAP" | nl -w2 -s'. '
fi

echo "🎯 Target ARNs (${#ARNS[@]}):"
for a in "${ARNS[@]}"; do
  if [[ "$a" != arn:* ]]; then
    echo "  • $a  ⚠️ not an ARN (did you mean an SSM parameter ARN?)"
  else
    echo "  • $a"
  fi
done

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY_RUN=1: would apply the above tags to the listed ARNs."
  rm -rf "$TMP_DIR"; exit 0
fi

echo "🚀 Applying tags via Resource Groups Tagging API..."
set +e
aws resourcegroupstaggingapi tag-resources \
  --profile "$PROFILE" \
  --region "$REGION" \
  --resource-arn-list "${ARNS[@]}" \
  --tags file://"$FINAL_MAP"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to apply tags (exit $STATUS)."
  rm -rf "$TMP_DIR"; exit $STATUS
fi

echo "✅ Tags applied to ${#ARNS[@]} ARN(s)."
if [[ "$PRINT_KEYS" == "true" ]]; then
  echo "📝 Applied tag keys (confirmation):"
  jq -r 'keys[]' "$FINAL_MAP" | nl -w2 -s'. '
fi

rm -rf "$TMP_DIR"
