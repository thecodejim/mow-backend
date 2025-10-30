#!/usr/bin/env bash
# delete-ec2-keypair.sh
# Delete an EC2 SSH key pair by its KeyName.
#
# Notes:
# - Defaults to DRY_RUN=1 (preview). Use DRY_RUN=0 to actually delete.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
#
# Usage:
#   ./delete-ec2-keypair.sh --region <region> --name <key-name> [--profile <aws-profile>] [--print-info 1]
#
# Examples:
#   # Preview deletion (default DRY_RUN=1)
#   ./aws/scripts/delete-ec2-keypair.sh --region us-east-1 --name my-key
#
#   # Delete for real
#   DRY_RUN=0 ./aws/scripts/delete-ec2-keypair.sh --profile admin-cli-sso --region us-east-1 --name my-key --print-info 1

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  delete-ec2-keypair.sh --region <region> --name <key-name> [--profile <name>] [--print-info 1]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --name <key-name>  EC2 KeyPair name to delete (required)
  --print-info 1     Show KeyPair details prior to deletion
  -h, --help         Show this help

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Perform deletion
USAGE
  exit 1
}

need aws
need jq

PROFILE="${AWS_PROFILE:-}"
REGION=""
NAME=""
PRINT_INFO="0"
DRY="${DRY_RUN:-1}"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    PROFILE="${2-}"; shift 2 ;;
    --region)     REGION="${2-}"; shift 2 ;;
    --name)       NAME="${2-}"; shift 2 ;;
    --print-info) PRINT_INFO="${2-1}"; shift 2 ;;
    -h|--help)    usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

# Validate
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ -n "$NAME"   ]] || { echo "❌ --name is required."; usage; }

echo "🗑️  EC2 delete key pair"
echo "  • profile: ${PROFILE:-<default>}"
echo "  • region:  $REGION"
echo "  • name:    $NAME"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to delete."

# Build base AWS args (with/without profile)
if [[ -n "$PROFILE" ]]; then
  BASE=(aws --profile "$PROFILE" --region "$REGION" ec2)
else
  BASE=(aws --region "$REGION" ec2)
fi

# Existence / metadata check
set +e
DESC_JSON="$("${BASE[@]}" describe-key-pairs --key-names "$NAME" --output json 2>&1)"
STATUS=$?
set -e
if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to describe key pair (does it exist / correct region?):"
  echo "$DESC_JSON"
  exit $STATUS
fi

# Extract details
KP_ID=$(echo "$DESC_JSON" | jq -r '.KeyPairs[0].KeyPairId // "-"')
KP_FP=$(echo "$DESC_JSON" | jq -r '.KeyPairs[0].KeyFingerprint // "-"')
TAG_COUNT=$(echo "$DESC_JSON" | jq -r '(.KeyPairs[0].Tags // []) | length')

echo "🔎 Found:"
echo "  • id:          $KP_ID"
echo "  • fingerprint: $KP_FP"
echo "  • tag count:   $TAG_COUNT"

if [[ "$PRINT_INFO" == "1" ]]; then
  if [[ "$TAG_COUNT" != "0" ]]; then
    echo "🏷️  Tags:"
    echo "$DESC_JSON" | jq -r '.KeyPairs[0].Tags[] | "  • \(.Key)=\(.Value)"'
  else
    echo "🏷️  Tags: (none)"
  fi
fi

# DRY preview
DELETE_CMD=("${BASE[@]}" delete-key-pair --key-name "$NAME")
if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  printf '    %q ' "${DELETE_CMD[@]}"; echo
  exit 0
fi

# Delete
echo "🚀 Deleting key pair..."
set +e
"${DELETE_CMD[@]}" >/dev/null 2>&1
DEL_STATUS=$?
set -e

if [[ $DEL_STATUS -ne 0 ]]; then
  echo "❌ Delete failed (exit $DEL_STATUS)."
  exit $DEL_STATUS
fi

echo "✅ Deleted key pair: $NAME"