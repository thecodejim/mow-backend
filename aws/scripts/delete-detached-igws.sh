#!/bin/bash
# delete-detached-igws.sh
# Deletes Internet Gateways (IGWs) that have NO VPC attachments across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) similar to the other scripts in this toolkit.
#
# Usage:
#   ./delete-detached-igws.sh <aws-profile>
#   DRY_RUN=0 ./delete-detached-igws.sh admin-cli-sso
#
# Notes:
# - Scans all regions returned by `aws ec2 describe-regions` for the provided profile.
# - Only IGWs with zero attachments are candidates for deletion.
# - With DRY_RUN=1 (default), it will ONLY list what it would delete.
# - With DRY_RUN=0, it will perform deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
DRY="${DRY_RUN:-1}"

if ! command -v jq >/dev/null 2>&1; then
  echo "❌ jq is required but not installed. Please install jq and retry."
  exit 1
fi

echo "🔎 Scanning for DETACHED Internet Gateways in ALL regions using profile: $PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

# Fetch regions for the given profile
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text --profile "$PROFILE")

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_FOUND=0
TOTAL_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  set +e
  IGW_JSON=$(aws ec2 describe-internet-gateways \
    --region "$r" --profile "$PROFILE" \
    --query 'InternetGateways[?length(Attachments)==`0`].{Id:InternetGatewayId,Name:Tags[?Key==`Name`]|[0].Value}' \
    --output json 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT=$(echo "$IGW_JSON" | jq 'length')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  # Pretty list
  echo "$IGW_JSON" | jq -r '.[] | "  • \(.Id)  name=\(.Name // "-")"'

  # Delete or simulate
  for row in $(echo "$IGW_JSON" | jq -c '.[]'); do
    igw=$(echo "$row" | jq -r '.Id')
    name=$(echo "$row" | jq -r '.Name // "-"')

    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would delete $igw (name=$name)"
      continue
    fi

    echo "  🗑️  deleting $igw (name=$name)"
    set +e
    aws ec2 delete-internet-gateway --internet-gateway-id "$igw" --region "$r" --profile "$PROFILE" \
      >/dev/null 2>&1
    DEL_STATUS=$?
    set -e

    if [[ $DEL_STATUS -eq 0 ]]; then
      TOTAL_DELETED=$((TOTAL_DELETED + 1))
    else
      echo "  ⚠️  Failed to delete $igw — continuing."
    fi
  done

done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d detached internet gateway(s) across regions.\n" "$TOTAL_FOUND"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed. Re-run with DRY_RUN=0 to actually delete."
else
  printf "✅ Deletions initiated for %d internet gateway(s).\n" "$TOTAL_DELETED"
fi
