#!/usr/bin/env bash
# ssm-list-param-keys.sh
# List SSM Parameter Store keys (names), with optional prefix/contains filters.
#
# Usage:
#   ./ssm-list-param-keys.sh \
#     --region <region> \
#     [--profile <aws-profile>] \
#     [--prefix <path-prefix>] \
#     [--contains <substring>] \
#     [--limit <N>] \
#     [--raw 1]
#
# Examples:
#   # Basic (uses ambient creds or $AWS_PROFILE if set)
#   ./ssm-list-param-keys.sh --region us-east-1
#
#   # Filter by prefix and substring, print raw names only
#   ./ssm-list-param-keys.sh --profile admin-cli-sso --region us-east-1 --prefix "/mow/backend/" --contains "DATABASE" --raw 1
#
# Options:
#   --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
#   --region <region>  AWS region (required unless configured in environment)
#   --prefix <path>    Filter: begins with path
#   --contains <sub>   Filter: name contains substring
#   --limit <N>        Stop after N results
#   --raw 1            Print names only; summary goes to stderr
#   -h, --help         Show this help
#
# Notes:
#   - Requires: aws, jq
#   - Uses pagination with --next-token. Page size is 50 (API max).

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-list-param-keys.sh --region <region> [--profile <name>] [--prefix <path>] [--contains <sub>] [--limit <N>] [--raw 1]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --prefix <path>    Filter: begins with path
  --contains <sub>   Filter: name contains substring
  --limit <N>        Stop after N results
  --raw 1            Print names only; summary to stderr
  -h, --help         Show this help
USAGE
  exit 1
}

need aws; need jq

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
PREFIX=""
CONTAINS=""
LIMIT=""
RAW="0"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)  PROFILE="${2-}"; shift 2 ;;
    --region)   REGION="${2-}"; shift 2 ;;
    --prefix)   PREFIX="${2-}"; shift 2 ;;
    --contains) CONTAINS="${2-}"; shift 2 ;;
    --limit)    LIMIT="${2-}"; shift 2 ;;
    --raw)      RAW="${2-1}"; shift 2 ;;
    -h|--help)  usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }

# Optional filters → AWS CLI args
declare -a FILTER_ARGS; FILTER_ARGS=()
[[ -n "$PREFIX"   ]] && FILTER_ARGS+=(--parameter-filters "Key=Name,Option=BeginsWith,Values=$PREFIX")
[[ -n "$CONTAINS" ]] && FILTER_ARGS+=(--parameter-filters "Key=Name,Option=Contains,Values=$CONTAINS")

TMP="$(mktemp)"; : > "$TMP"
NEXT_TOKEN=""
FETCHED=0
PAGE_SIZE=50  # API MaxResults (10..50)

echo "🔎 Listing SSM Parameters"
echo "  • profile:        ${PROFILE:-<default>}"
echo "  • region:         $REGION"
[[ -n "$PREFIX"   ]] && echo "  • prefix filter:  $PREFIX"
[[ -n "$CONTAINS" ]] && echo "  • contains:       $CONTAINS"
[[ -n "$LIMIT"    ]] && echo "  • limit:          $LIMIT"
[[ "$RAW" == "1"  ]] && echo "  • raw:            yes"

while : ; do
  if [[ -n "$PROFILE" ]]; then
    CMD=(aws --profile "$PROFILE" ssm describe-parameters --region "$REGION" --max-results "$PAGE_SIZE" --output json)
  else
    CMD=(aws ssm describe-parameters --region "$REGION" --max-results "$PAGE_SIZE" --output json)
  fi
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

if [[ "$RAW" == "1" ]]; then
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
