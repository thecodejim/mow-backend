#!/usr/bin/env bash
# ssm-list-param-keys.sh
# List SSM Parameter Store keys (names), with optional prefix/contains filters.

set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <aws-profile> <region> [--prefix <path-prefix>] [--contains <substring>] [--limit <N>] [--raw]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

PROFILE="$1"
REGION="$2"
shift 2

PREFIX=""
CONTAINS=""
LIMIT=""
RAW="false"

while (( "$#" )); do
  case "${1:-}" in
    --prefix)   [[ -n "${2:-}" ]] || { echo "❌ --prefix requires a value"; exit 1; }; PREFIX="$2"; shift 2;;
    --contains) [[ -n "${2:-}" ]] || { echo "❌ --contains requires a value"; exit 1; }; CONTAINS="$2"; shift 2;;
    --limit)    [[ -n "${2:-}" ]] || { echo "❌ --limit requires a number"; exit 1; }; LIMIT="$2"; shift 2;;
    --raw)      RAW="true"; shift;;
    -*)         echo "❌ Unknown option: $1"; exit 1;;
    *)          echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

# Optional filters
declare -a FILTER_ARGS; FILTER_ARGS=()
[[ -n "$PREFIX" ]]   && FILTER_ARGS+=(--parameter-filters "Key=Name,Option=BeginsWith,Values=$PREFIX")
[[ -n "$CONTAINS" ]] && FILTER_ARGS+=(--parameter-filters "Key=Name,Option=Contains,Values=$CONTAINS")

TMP="$(mktemp)"; > "$TMP"
NEXT_TOKEN=""
FETCHED=0
PAGE_SIZE=50  # API MaxResults (10..50)

echo "🔎 Listing SSM Parameters (profile: $PROFILE, region: $REGION)"
[[ -n "$PREFIX" ]]   && echo "  • prefix filter:   $PREFIX"
[[ -n "$CONTAINS" ]] && echo "  • contains filter: $CONTAINS"
[[ -n "$LIMIT" ]]    && echo "  • limit:           $LIMIT"

while : ; do
  CMD=(aws ssm describe-parameters
       --profile "$PROFILE"
       --region "$REGION"
       --max-results "$PAGE_SIZE"
       --output json)

  (( ${#FILTER_ARGS[@]} > 0 )) && CMD+=("${FILTER_ARGS[@]}")
  [[ -n "$NEXT_TOKEN" ]] && CMD+=(--next-token "$NEXT_TOKEN")

  ERR_FILE="$(mktemp)"
  set +e
  RESP_JSON="$("${CMD[@]}" 2>"$ERR_FILE")"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "❌ Failed to describe parameters:"
    cat "$ERR_FILE"
    rm -f "$ERR_FILE" "$TMP"
    exit $STATUS
  fi
  rm -f "$ERR_FILE"

  NAMES_THIS_PAGE=$(echo "$RESP_JSON" | jq -r '.Parameters[].Name')
  NEXT_TOKEN=$(echo "$RESP_JSON" | jq -r '.NextToken // empty')

  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    echo "$name" >> "$TMP"
    FETCHED=$((FETCHED + 1))
    if [[ -n "$LIMIT" && "$FETCHED" -ge "$LIMIT" ]]; then
      NEXT_TOKEN=""
      break
    fi
  done <<< "$NAMES_THIS_PAGE"

  [[ -z "$NEXT_TOKEN" ]] && break
done

COUNT=$(wc -l < "$TMP" | tr -d '[:space:]')

if [[ "$RAW" == "true" ]]; then
  cat "$TMP"
  echo "📊 Total: $COUNT parameter name(s)" >&2
  rm -f "$TMP"
  exit 0
fi

if [[ "$COUNT" -eq 0 ]]; then
  echo "(none found)"
else
  nl -w2 -s'. ' "$TMP"
fi

echo "📊 Total: $COUNT parameter name(s)"
rm -f "$TMP"
