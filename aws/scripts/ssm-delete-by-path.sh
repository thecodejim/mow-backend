#!/usr/bin/env bash
# ssm-delete-by-path.sh
# Delete ALL SSM parameters under a given path prefix (recursive).
# DRY_RUN=1 (default) previews; DRY_RUN=0 performs deletions in batches of 10.
#
# Usage:
#   ./ssm-delete-by-path.sh <aws-profile> <region> <path-prefix> [--contains <substr>] [--print-names]
#
# Examples:
#   # Preview everything under /mow_3_0/backend/
#   ./ssm-delete-by-path.sh admin-cli-sso us-east-1 /mow_3_0/backend/ --print-names
#
#   # Apply for real
#   DRY_RUN=0 ./ssm-delete-by-path.sh admin-cli-sso us-east-1 /mow_3_0/backend/
#
# Notes:
#   - Requires: aws, jq
#   - Uses get-parameters-by-path (recursive) + delete-parameters (batches of up to 10 names)
#   - You need ssm:GetParametersByPath and ssm:DeleteParameters permissions.

set -euo pipefail

if [[ $# -lt 3 ]]; then
  echo "Usage: $0 <aws-profile> <region> <path-prefix> [--contains <substr>] [--print-names]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

PROFILE="$1"; REGION="$2"; PREFIX="$3"
shift 3

CONTAINS=""
PRINT_NAMES="false"

while (( "$#" )); do
  case "${1:-}" in
    --contains) [[ -n "${2:-}" ]] || { echo "❌ --contains requires a value"; exit 1; }; CONTAINS="$2"; shift 2;;
    --print-names) PRINT_NAMES="true"; shift;;
    -*) echo "❌ Unknown option: $1"; exit 1;;
    *)  echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

DRY="${DRY_RUN:-1}"

[[ "$PREFIX" == /* ]] || echo "⚠️  Path prefix usually begins with '/': got '$PREFIX'"
[[ "${PREFIX: -1}" == "/" ]] || echo "ℹ️  Consider ending the prefix with '/': '$PREFIX/' to avoid accidental partial matches."

echo "🗑️  Deleting SSM parameters by path (recursive)"
echo "  • profile: $PROFILE"
echo "  • region:  $REGION"
echo "  • prefix:  $PREFIX"
[[ -n "$CONTAINS" ]] && echo "  • contains filter: $CONTAINS"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

TMP_DIR="$(mktemp -d)"; trap 'rm -rf "$TMP_DIR"' EXIT
NAMES_FILE="$TMP_DIR/names.txt"; : > "$NAMES_FILE"

# Paginate get-parameters-by-path (API uses NextToken, max-results 10)
NEXT_TOKEN=""
PAGE_SIZE=10

while : ; do
  CMD=(aws --no-cli-pager ssm get-parameters-by-path
        --profile "$PROFILE"
        --region "$REGION"
        --path "$PREFIX"
        --recursive
        --max-results "$PAGE_SIZE"
        --output json
        --with-decryption)  # decryption not required for delete, but harmless

  [[ -n "$NEXT_TOKEN" ]] && CMD+=(--next-token "$NEXT_TOKEN")

  ERR_FILE="$(mktemp)"
  set +e
  RESP_JSON="$("${CMD[@]}" 2>"$ERR_FILE")"
  STATUS=$?
  set -e
  if [[ $STATUS -ne 0 ]]; then
    echo "❌ Failed to list parameters under '$PREFIX':"
    cat "$ERR_FILE"
    rm -f "$ERR_FILE"
    exit $STATUS
  fi
  rm -f "$ERR_FILE"

  # Extract names; apply optional contains filter in jq for correctness
  if [[ -n "$CONTAINS" ]]; then
    echo "$RESP_JSON" | jq -r --arg c "$CONTAINS" '.Parameters[].Name | select(contains($c))' >> "$NAMES_FILE"
  else
    echo "$RESP_JSON" | jq -r '.Parameters[].Name' >> "$NAMES_FILE"
  fi

  NEXT_TOKEN="$(echo "$RESP_JSON" | jq -r '.NextToken // empty')"
  [[ -z "$NEXT_TOKEN" ]] && break
done

TOTAL=$(wc -l < "$NAMES_FILE" | tr -d '[:space:]')
if [[ "$TOTAL" -eq 0 ]]; then
  echo "ℹ️  No parameters found for the given criteria."
  exit 0
fi

echo "🔢 Found $TOTAL parameter(s) to delete."
if [[ "$PRINT_NAMES" == "true" ]]; then
  nl -w2 -s'. ' "$NAMES_FILE"
fi

# Delete in batches of up to 10 names
DELETED=0
FAILED=0

delete_batch() {
  # args: up to 10 names
  local -a batch=( "$@" )
  if [[ "$DRY" != "0" ]]; then
    echo "↪️  DRY RUN — would delete ${#batch[@]} parameter(s):"
    for n in "${batch[@]}"; do echo "    • $n"; done
    return 0
  fi

  ERR_FILE="$(mktemp)"
  set +e
  # shellcheck disable=SC2086  # we intentionally expand as multiple args
  RESP="$(aws --no-cli-pager ssm delete-parameters \
      --profile "$PROFILE" \
      --region "$REGION" \
      --names "${batch[@]}" \
      --output json 2>"$ERR_FILE")"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "❌ delete-parameters failed:"
    cat "$ERR_FILE"
    rm -f "$ERR_FILE"
    FAILED=$((FAILED + ${#batch[@]}))
    return $STATUS
  fi
  rm -f "$ERR_FILE"

  # Count successes/failures from the response
  OK=$(echo "$RESP" | jq '.DeletedParameters | length')
  BAD=$(echo "$RESP" | jq '.InvalidParameters | length')
  DELETED=$((DELETED + OK))
  FAILED=$((FAILED + BAD))

  if [[ "$BAD" -gt 0 ]]; then
    echo "⚠️  Some names were invalid or not found:"
    echo "$RESP" | jq -r '.InvalidParameters[] | "    • \(. )"'
  fi
  return 0
}

# Read names and send in chunks
BATCH=()
COUNT_IN_BATCH=0
while IFS= read -r NAME; do
  [[ -z "$NAME" ]] && continue
  BATCH+=( "$NAME" )
  COUNT_IN_BATCH=$((COUNT_IN_BATCH + 1))
  if [[ $COUNT_IN_BATCH -ge 10 ]]; then
    delete_batch "${BATCH[@]}"
    BATCH=(); COUNT_IN_BATCH=0
  fi
done < "$NAMES_FILE"

# Flush remainder
if [[ $COUNT_IN_BATCH -gt 0 ]]; then
  delete_batch "${BATCH[@]}"
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📊 Summary:"
echo "  total matched: $TOTAL"
if [[ "$DRY" != "0" ]]; then
  echo "  DRY RUN: no deletions performed."
else
  echo "  deleted:     $DELETED"
  echo "  not found:   $FAILED"
fi
