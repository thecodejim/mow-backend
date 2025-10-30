#!/usr/bin/env bash
# ssm-delete-by-path.sh
# Deletes ALL SSM parameters under a given path prefix (recursive).
#
# Usage:
#   ./ssm-delete-by-path.sh --profile <aws-profile> --region <region> --path <path-prefix> [--contains <substr>] [--print-names] [--dry-run 0|1]
#
# Examples:
#   # Preview everything under /mow/backend/
#   ./ssm-delete-by-path.sh --profile admin-cli-sso --region us-east-1 --path /mow/backend/ --print-names
#
#   # Actually delete
#   ./ssm-delete-by-path.sh --profile admin-cli-sso --region us-east-1 --path /mow/backend/ --dry-run 0
#
# Notes:
#   - Requires: aws, jq
#   - Uses get-parameters-by-path (recursive) + delete-parameters (batches of up to 10)
#   - Needs ssm:GetParametersByPath + ssm:DeleteParameters permissions.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

usage() {
  cat <<'USAGE'
Usage:
  ssm-delete-by-path.sh --profile <aws-profile> --region <region> --path <path-prefix>
                        [--contains <substr>] [--print-names] [--dry-run 0|1]

Options:
  --profile        AWS profile name (required)
  --region         AWS region (required)
  --path           SSM parameter path prefix (required)
  --contains       Optional substring filter for parameter names
  --print-names    Print matched parameter names
  --dry-run        1 (default) to preview; 0 to actually delete
USAGE
  exit 1
}

# ---------------- Args ----------------
PROFILE=""
REGION=""
PREFIX=""
CONTAINS=""
PRINT_NAMES="false"
DRY="1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2:-}"; shift 2;;
    --region) REGION="${2:-}"; shift 2;;
    --path) PREFIX="${2:-}"; shift 2;;
    --contains) CONTAINS="${2:-}"; shift 2;;
    --print-names) PRINT_NAMES="true"; shift;;
    --dry-run) DRY="${2:-1}"; shift 2;;
    -h|--help) usage;;
    *) echo "❌ Unknown option: $1"; usage;;
  esac
done

[[ -z "$PROFILE" ]] && { echo "❌ --profile is required"; usage; }
[[ -z "$REGION" ]] && { echo "❌ --region is required"; usage; }
[[ -z "$PREFIX" ]] && { echo "❌ --path is required"; usage; }

[[ "$PREFIX" == /* ]] || echo "⚠️  Path prefix should begin with '/': got '$PREFIX'"
[[ "${PREFIX: -1}" == "/" ]] || echo "ℹ️  Consider ending with '/': '$PREFIX/' to avoid partial matches."

echo "🗑️  Deleting SSM parameters by path (recursive)"
echo "  • profile: $PROFILE"
echo "  • region:  $REGION"
echo "  • prefix:  $PREFIX"
[[ -n "$CONTAINS" ]] && echo "  • contains filter: $CONTAINS"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Use --dry-run 0 to actually delete."

TMP_DIR="$(mktemp -d)"; trap 'rm -rf "$TMP_DIR"' EXIT
NAMES_FILE="$TMP_DIR/names.txt"; : > "$NAMES_FILE"

# ---------------- Fetch parameter names (paginated) ----------------
PAGE_SIZE=10
NEXT_TOKEN=""
PAGE_COUNT=0

while true; do
  PAGE_COUNT=$((PAGE_COUNT + 1))
  echo "📜 Fetching parameters (page $PAGE_COUNT, token: ${NEXT_TOKEN:-<none>})..."

  # Build command dynamically
  CMD=(aws --no-cli-pager ssm get-parameters-by-path
        --profile "$PROFILE"
        --region "$REGION"
        --path "$PREFIX"
        --recursive
        --max-results "$PAGE_SIZE"
        --output json
        --with-decryption)

  [[ -n "$NEXT_TOKEN" ]] && CMD+=(--next-token "$NEXT_TOKEN")

  # Execute command and capture both stdout and potential errors
  if ! RESP_JSON="$("${CMD[@]}" 2>&1)"; then
    echo "❌ AWS CLI command failed: $RESP_JSON"
    exit 1
  fi

  # Check if response is valid JSON
  if ! echo "$RESP_JSON" | jq . >/dev/null 2>&1; then
    echo "❌ Invalid JSON response: $RESP_JSON"
    exit 1
  fi

  # Extract parameter names and count them properly
  PARAM_NAMES=$(echo "$RESP_JSON" | jq -r '.Parameters[]?.Name // empty')
  PARAM_COUNT=0

  if [[ -n "$PARAM_NAMES" ]]; then
    # Apply contains filter if specified
    while IFS= read -r param_name; do
      [[ -z "$param_name" ]] && continue
      if [[ -z "$CONTAINS" ]] || [[ "$param_name" == *"$CONTAINS"* ]]; then
        echo "$param_name" >> "$NAMES_FILE"
        PARAM_COUNT=$((PARAM_COUNT + 1))
      fi
    done <<< "$PARAM_NAMES"
  fi

  echo "  → Found $PARAM_COUNT parameter(s) in this page"

  # Get the next token
  NEXT_TOKEN=$(echo "$RESP_JSON" | jq -r '.NextToken // empty')

  # Check if we should continue
  if [[ -z "$NEXT_TOKEN" ]] || [[ "$NEXT_TOKEN" == "null" ]]; then
    echo "✅ No more pages (finished after $PAGE_COUNT page(s))."
    break
  fi
done

TOTAL=$(wc -l < "$NAMES_FILE" 2>/dev/null || echo "0")
if [[ "$TOTAL" -eq 0 ]]; then
  echo "ℹ️  No parameters found for the given criteria."
  exit 0
fi

echo "🔢 Found $TOTAL parameter(s) total."
[[ "$PRINT_NAMES" == "true" ]] && echo "📋 Parameter names:" && nl -w2 -s'. ' "$NAMES_FILE"

# ---------------- Delete in batches ----------------
DELETED=0
FAILED=0
BATCH=()

delete_batch() {
  local batch=("$@")
  if [[ "$DRY" != "0" ]]; then
    echo "↪️  DRY RUN — would delete ${#batch[@]} parameter(s):"
    for n in "${batch[@]}"; do echo "    • $n"; done
    return
  fi

  echo "🗑️  Deleting batch of ${#batch[@]} parameter(s)..."
  if RESP="$(aws --no-cli-pager ssm delete-parameters \
      --profile "$PROFILE" \
      --region "$REGION" \
      --names "${batch[@]}" \
      --output json 2>&1)"; then

    OK=$(echo "$RESP" | jq '.DeletedParameters | length' 2>/dev/null || echo "0")
    BAD=$(echo "$RESP" | jq '.InvalidParameters | length' 2>/dev/null || echo "0")
    DELETED=$((DELETED + OK))
    FAILED=$((FAILED + BAD))

    echo "  ✅ Deleted: $OK, Invalid: $BAD"
    [[ "$BAD" -gt 0 ]] && echo "⚠️  Invalid parameters:" && echo "$RESP" | jq -r '.InvalidParameters[]?' 2>/dev/null || true
  else
    echo "❌ Delete command failed: $RESP"
    FAILED=$((FAILED + ${#batch[@]}))
  fi
}

# Process deletions in batches
BATCH_COUNT=0
while IFS= read -r NAME; do
  [[ -z "$NAME" ]] && continue
  BATCH+=("$NAME")
  if [[ "${#BATCH[@]}" -ge 10 ]]; then
    BATCH_COUNT=$((BATCH_COUNT + 1))
    echo "🔄 Processing batch $BATCH_COUNT..."
    delete_batch "${BATCH[@]}"
    BATCH=()
  fi
done < "$NAMES_FILE"

# Handle remaining items in final batch
[[ "${#BATCH[@]}" -gt 0 ]] && {
  BATCH_COUNT=$((BATCH_COUNT + 1))
  echo "🔄 Processing final batch $BATCH_COUNT..."
  delete_batch "${BATCH[@]}"
}

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📊 Summary:"
echo "  total matched: $TOTAL"
if [[ "$DRY" != "0" ]]; then
  echo "  DRY RUN: no deletions performed."
else
  echo "  deleted:     $DELETED"
  echo "  failed:      $FAILED"
fi
