#!/usr/bin/env bash
# ec2-apply-tags.sh
# Apply standardized + layered tags to EC2-family resources by ID.
#
# Layering model (docker-compose style):
#   - Provide one or more tag files with -f <file> ... in order.
#   - Each file is a JSON ARRAY of {"Key":"...","Value":"..."}.
#   - Later files override earlier ones on duplicate Key ("last write wins").
#   - After files are merged, dynamic/custom tags are appended last and override all.
#
# Usage:
#   ./ec2-apply-tags.sh <aws-profile> <region> \
#     -f aws/tags/backend/base.json [-f aws/tags/backend/django.json] ... \
#     [--name <NAME>] \
#     [--tag '{"Key":"mow:owner","Value":"platform-team"}' ...] \
#     [--print-keys] \
#     -- <resource-id> [more-ids...]
#
# Notes for --tag JSON:
#   - Pass a JSON OBJECT with "Key" and "Value" strings.
#   - Example (quote properly for your shell):
#       --tag '{"Key":"mow:owner","Value":"platform-team"}'
#
# DRY RUN:
#   DRY_RUN=1 (default) -> preview only
#   DRY_RUN=0           -> actually apply tags
#
# Requirements:
#   - aws cli v2 authenticated (aws sso login --profile <profile>)
#   - jq installed

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> <region> -f <tags.json> [-f <more.json> ...] [--name <NAME>] [--tag '{\"Key\":\"K\",\"Value\":\"V\"}' ...] [--print-keys] -- <resource-id> [more-ids...]"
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
declare -a RAW_TAGS_JSON=()
NAME_TAG=""
PRINT_KEYS="false"

# Parse flags until '--'
while (( "$#" )); do
  case "${1:-}" in
    -f)
      [[ -z "${2:-}" ]] && { echo "❌ -f requires a filename"; exit 1; }
      FILES+=("${2}")
      shift 2 ;;
    --tag)
      [[ -z "${2:-}" ]] && { echo "❌ --tag requires a JSON object like '{\"Key\":\"K\",\"Value\":\"V\"}'"; exit 1; }
      RAW_TAGS_JSON+=("${2}")
      shift 2 ;;
    --name)
      [[ -z "${2:-}" ]] && { echo "❌ --name requires a value"; exit 1; }
      NAME_TAG="${2}"
      shift 2 ;;
    --print-keys)
      PRINT_KEYS="true"
      shift ;;
    --)
      shift
      break ;;
    -*)
      echo "❌ Unknown option: $1"
      exit 1 ;;
    *)
      # reached a positional arg (resource id) without '--'
      break ;;
  esac
done

if [[ ${#FILES[@]} -eq 0 ]]; then
  echo "❌ Provide at least one tags file with -f <file>. Files are layered in the order given."
  exit 1
fi

if [[ $# -lt 1 ]]; then
  echo "❌ Provide at least one EC2 resource ID after '--'."
  exit 1
fi

RES_IDS=("$@")

# Dynamics via env (still appended last)
: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
MANAGED_BY=$(
  if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
    echo "cicd"
  else
    echo "manual"
  fi
)

TMP_DIR="$(mktemp -d)"
FINAL_JSON="$TMP_DIR/final.json"
printf '[]' > "$FINAL_JSON"

# Helper: merge an input array file into FINAL_JSON with last-write-wins on Key
merge_array_file() {
  local file="$1"
  [[ -f "$file" ]] || { echo "❌ tags file not found: $file"; exit 1; }
  # Validate it's an array of objects with Key/Value
  if ! jq -e 'type=="array" and all(.[]?; has("Key") and has("Value"))' "$file" >/dev/null 2>&1; then
    echo "❌ tags file must be a JSON ARRAY of {\"Key\",\"Value\"} objects: $file"
    exit 1
  fi
  jq -s '
    (.[0] + .[1])
    | group_by(.Key)
    | map(last)
  ' "$FINAL_JSON" "$file" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}

# Helper: append/override a single Key/Value (from strings)
append_kv() {
  local k="$1" v="$2"
  jq --arg k "$k" --arg v "$v" \
     -s '.[0] + [{"Key":$k,"Value":$v}] | group_by(.Key) | map(last)' \
     "$FINAL_JSON" > "$FINAL_JSON.tmp" && mv "$FINAL_JSON.tmp" "$FINAL_JSON"
}

# Helper: validate a --tag JSON and return key/value via stdout (key<tab>value)
extract_kv_from_json() {
  local json="$1"
  # Ensure object with string Key and Value
  if ! echo "$json" | jq -e 'type=="object" and (.Key|type=="string") and (.Value|type=="string")' >/dev/null 2>&1; then
    echo "❌ --tag must be a JSON object with string fields: {\"Key\":\"...\",\"Value\":\"...\"}" >&2
    return 1
  fi
  local key val
  key="$(echo "$json" | jq -r '.Key')"
  val="$(echo "$json" | jq -r '.Value')"
  printf "%s\t%s" "$key" "$val"
}

echo "🔖 Preparing tags for EC2 resources using profile: $PROFILE, region: $REGION"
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
for raw in "${RAW_TAGS_JSON[@]}"; do
  kv="$(extract_kv_from_json "$raw")" || exit 1
  key="${kv%%$'\t'*}"
  val="${kv#*$'\t'}"
  [[ -z "$key" ]] && { echo "❌ --tag with empty Key is not allowed"; exit 1; }
  append_kv "$key" "$val"
done

TAG_COUNT="$(jq 'length' "$FINAL_JSON")"
if [[ "$TAG_COUNT" -gt 50 ]]; then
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

echo "🎯 Target resources (${#RES_IDS[@]}):"
printf '  • %s\n' "${RES_IDS[@]}"

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY_RUN=1: would apply the above tags to the listed resources."
  rm -rf "$TMP_DIR"
  exit 0
fi

echo "🚀 Applying tags via EC2 create-tags..."
set +e
aws ec2 create-tags \
  --profile "$PROFILE" \
  --region "$REGION" \
  --resources "${RES_IDS[@]}" \
  --tags file://"$FINAL_JSON"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to apply tags (exit $STATUS)."
  rm -rf "$TMP_DIR"
  exit $STATUS
fi

echo "✅ Tags applied to ${#RES_IDS[@]} resource(s)."

# After real apply, re-echo keys if requested
if [[ "$PRINT_KEYS" == "true" ]]; then
  echo "📝 Applied tag keys (confirmation):"
  jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '
fi

rm -rf "$TMP_DIR"
