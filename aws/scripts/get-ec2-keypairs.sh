#!/usr/bin/env bash
# get-ec2-keypairs.sh
# List EC2 SSH key pairs in a region. Supports optional name filtering and raw JSON output.
#
# Usage:
#   ./get-ec2-keypairs.sh --region <region> [--profile <aws-profile>] [--name <exact-name>] [--contains <substr>] [--raw]
#
# Examples:
#   # List all key pairs in region (using $AWS_PROFILE if set)
#   ./aws/scripts/get-ec2-keypairs.sh --region us-east-1
#
#   # Exact name match
#   ./aws/scripts/get-ec2-keypairs.sh --region us-east-1 --name my-keypair
#
#   # Substring match
#   ./aws/scripts/get-ec2-keypairs.sh --region us-east-1 --contains prod-
#
#   # Raw JSON output
#   ./aws/scripts/get-ec2-keypairs.sh --region us-east-1 --raw
#
# Notes:
# - If --profile is omitted, $AWS_PROFILE will be used if set, otherwise the default credential chain.
# - Output (non-raw) prints a numbered list with KeyName, KeyPairId, and Fingerprint.

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  get-ec2-keypairs.sh --region <region> [--profile <name>] [--name <exact>] [--contains <substr>] [--raw]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --name <exact>     Exact KeyPair name (filters results)
  --contains <sub>   Case-sensitive substring match against KeyPair name
  --raw              Print raw JSON from AWS (no local filtering)
  -h, --help         Show this help
USAGE
  exit 1
}

need aws
need jq

PROFILE="${AWS_PROFILE:-}"
REGION=""
FILTER_NAME=""
CONTAINS=""
RAW="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --region)  REGION="${2-}"; shift 2 ;;
    --name)    FILTER_NAME="${2-}"; shift 2 ;;
    --contains) CONTAINS="${2-}"; shift 2 ;;
    --raw)     RAW="1"; shift ;;
    -h|--help) usage ;;
    *) echo "❌ Unexpected arg: $1"; usage ;;
  esac
done

[[ -n "$REGION" ]] || { echo "❌ --region is required"; usage; }

echo "🔎 Listing EC2 key pairs"
echo "  • profile: ${PROFILE:-<default>}"
echo "  • region:  $REGION"
[[ -n "$FILTER_NAME" ]] && echo "  • exact name: $FILTER_NAME"
[[ -n "$CONTAINS" ]] && echo "  • contains:   $CONTAINS"
[[ "$RAW" == "1" ]] && echo "  • raw output: yes"

# Build AWS command
if [[ -n "$PROFILE" ]]; then
  CMD=(aws --profile "$PROFILE" ec2 describe-key-pairs --region "$REGION" --output json)
else
  CMD=(aws ec2 describe-key-pairs --region "$REGION" --output json)
fi

set +e
RESP="$("${CMD[@]}" 2>&1)"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to describe key pairs:"
  echo "$RESP"
  exit $STATUS
fi

if [[ "$RAW" == "1" ]]; then
  # Print raw AWS JSON
  echo "$RESP" | jq .
  exit 0
fi

# Local filtering & pretty listing
# Each element has: KeyName, KeyPairId, KeyFingerprint, Tags?
ITEMS_JSON="$(echo "$RESP" | jq '.KeyPairs')"

# Apply exact name or contains filters (if provided)
if [[ -n "$FILTER_NAME" ]]; then
  ITEMS_JSON="$(jq --arg n "$FILTER_NAME" '[.[] | select(.KeyName == $n)]' <<<"$ITEMS_JSON")"
elif [[ -n "$CONTAINS" ]]; then
  ITEMS_JSON="$(jq --arg s "$CONTAINS" '[.[] | select(.KeyName | contains($s))]' <<<"$ITEMS_JSON")"
fi

COUNT="$(jq 'length' <<<"$ITEMS_JSON")"
if [[ "$COUNT" -eq 0 ]]; then
  echo "(none found)"
  exit 0
fi

# Pretty print numbered list
jq -r '.[] | "\(.KeyName)\t\(.KeyPairId // "-")\t\(.KeyFingerprint // "-")"' <<<"$ITEMS_JSON" \
  | nl -w2 -s'. ' \
  | while IFS=$'\t' read -r num rest; do
      # nl put " 1. <line>", so `num` contains " 1. <KeyName>" — handle differently
      # Better to re-run without nl for precise formatting:
      true
    done >/dev/null

# Simpler, deterministic print:
i=1
while IFS=$'\t' read -r name id fp; do
  printf "%2d. %-36s  id=%-20s  fp=%s\n" "$i" "$name" "$id" "$fp"
  i=$((i+1))
done < <(jq -r '.[] | "\(.KeyName)\t\(.KeyPairId // "-")\t\(.KeyFingerprint // "-")"' <<<"$ITEMS_JSON")

echo "📊 Total: $COUNT key pair(s)"