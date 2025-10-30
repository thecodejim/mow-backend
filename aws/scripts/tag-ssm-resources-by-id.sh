#!/usr/bin/env bash
# tag-ssm-resources-by-id.sh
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
#   ./tag-ssm-resources-by-id.sh \
#     --region <region> \
#     -f aws/tags/backend/base.json [-f aws/tags/backend/postgres.json] ... \
#     [--profile <aws-profile>] \
#     [--resource-type <Parameter|Document|...>] \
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
#   ./tag-ssm-resources-by-id.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/stage.json \
#     --name-tag "mow-backend-postgres-stage" \
#     --print-keys 1 \
#     -- /mow/backend/postgres/stage/POSTGRES_DB
#
#   # Apply (set DRY_RUN=0)
#   DRY_RUN=0 ./tag-ssm-resources-by-id.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     -f aws/tags/backend/base.json \
#     -f aws/tags/backend/postgres.json \
#     -f aws/tags/backend/prod.json \
#     --name-tag "mow-backend-postgres-prod" \
#     --print-keys 1 \
#     -- /mow/backend/postgres/prod/POSTGRES_DB
#
# Requirements:
#   - AWS CLI v2 authenticated (e.g., aws sso login --profile <profile>)
#   - jq installed
#
# Notes:
#   - Default --resource-type is "Parameter". Other valid SSM types include Document, MaintenanceWindow, PatchBaseline, etc.
#   - For Parameters, resource-id is the parameter *name* (e.g., /path/to/param), not an ARN.
#   - DRY_RUN=1 (default) previews; DRY_RUN=0 applies.

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  tag-ssm-resources-by-id.sh \
    --region <region> \
    -f <tags.json> [-f <more.json> ...] \
    [--profile <name>] \
    [--resource-type <Parameter|Document|...>] \
    [--name-tag <NAME>] \
    [--tag '{"Key":"K","Value":"V"}' ...] \
    [--print-keys 1] \
    -- <resource-id> [more-ids...]

Options:
  --profile <name>        AWS CLI profile (default: $AWS_PROFILE)
  --region <region>       AWS region (required)
  -f <file>               Tags JSON array file (repeatable)
  --resource-type <type>  SSM resource type (default: Parameter)
  --name-tag <value>      Value for the 'Name' tag
  --tag <json>            Inline tag object: {"Key":"K","Value":"V"} (repeatable)
  --print-keys 1          Print tag keys after resolution
  -h, --help              Show this help

Env:
  DRY_RUN=1 (default)     Preview only
  DRY_RUN=0               Apply
  GIT_SHA, APP_VERSION    Optional; used for dynamic tags
USAGE
  exit 1
}

need jq
need aws

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
RESOURCE_TYPE="Parameter"
PRINT_KEYS="0"
declare -a FILES; FILES=()
declare -a RAW_TAGS_JSON; RAW_TAGS_JSON=()
NAME_TAG=""
DRY="${DRY_RUN:-1}"

# ---- Parse flags until '--'
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)       PROFILE="${2-}"; shift 2 ;;
    --region)        REGION="${2-}"; shift 2 ;;
    --resource-type) RESOURCE_TYPE="${2-}"; shift 2 ;;
    -f)              FILES+=("${2-}"); shift 2 ;;
    --name-tag)      NAME_TAG="${2-}"; shift 2 ;;
    --tag)           RAW_TAGS_JSON+=("${2-}"); shift 2 ;;
    --print-keys)    PRINT_KEYS="${2-1}"; shift 2 ;;
    -h|--help)       usage ;;
    --)              shift; break ;;
    *)               # end of flags (but without explicit --)
                     break ;;
  esac
done

# Remaining args are resource IDs
RES_IDS=("$@")

# Validation
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ ${#FILES[@]} -gt 0 ]] || { echo "❌ Provide at least one tags file with -f <file>."; usage; }
[[ ${#RES_IDS[@]} -gt 0 ]] || { echo "❌ Provide at least one SSM resource identifier after '--' (e.g., /path/to/param)."; usage; }

# Dynamic tags
: "${GIT_SHA:=unknown}"
: "${APP_VERSION:=unknown}"
TAGGED_AT="$(date -u -Iseconds)"
if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" || -n "${CI_COMMIT_SHA:-}" ]]; then
  MANAGED_BY="cicd"
else
  MANAGED_BY="manual"
fi

echo "🔖 Preparing SSM tags"
echo "  • profile:       ${PROFILE:-<default>}"
echo "  • region:        $REGION"
echo "  • resource-type: $RESOURCE_TYPE"
[[ -n "$NAME_TAG" ]] && echo "  • name tag:      $NAME_TAG"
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

echo "🎯 Target SSM resources (${#RES_IDS[@]}):"
for id in "${RES_IDS[@]}"; do
  if [[ "$RESOURCE_TYPE" == "Parameter" && "$id" != /* ]]; then
    echo "  • $id  ⚠️ expected a Parameter name starting with '/'"
  else
    echo "  • $id"
  fi
done

# --- Build base AWS command for tagging (array-style; add --profile if set)
build_tag_cmd() {
  local id="$1"
  if [[ -n "$PROFILE" ]]; then
    printf -v _cmd '%q %q %q %q %q %q %q %q %q %q' \
      aws --profile "$PROFILE" ssm add-tags-to-resource \
      --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION"
  else
    printf -v _cmd '%q %q %q %q %q %q %q %q' \
      aws ssm add-tags-to-resource \
      --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION"
  fi
  echo "$_cmd"
}

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute the following per resource:"
  for id in "${RES_IDS[@]}"; do
    if [[ -n "$PROFILE" ]]; then
      printf '    %q ' aws --profile "$PROFILE" ssm add-tags-to-resource --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION"; echo
    else
      printf '    %q ' aws ssm add-tags-to-resource --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION"; echo
    fi
  done
  exit 0
fi

echo "🚀 Applying tags..."
APPLIED=0
FAILED=0
for id in "${RES_IDS[@]}"; do
  echo "  ➤ tagging ($RESOURCE_TYPE): $id"
  if [[ -n "$PROFILE" ]]; then
    CMD=(aws --profile "$PROFILE" ssm add-tags-to-resource --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION")
  else
    CMD=(aws ssm add-tags-to-resource --resource-type "$RESOURCE_TYPE" --resource-id "$id" --tags "file://$FINAL_JSON" --region "$REGION")
  fi
  set +e
  "${CMD[@]}"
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
[[ "$PRINT_KEYS" == "1" ]] && { echo "📝 Applied tag keys:"; jq -r '.[].Key' "$FINAL_JSON" | nl -w2 -s'. '; }
