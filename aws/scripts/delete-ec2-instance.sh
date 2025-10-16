#!/bin/bash
# delete-ec2-instance.sh
# Terminates an EC2 instance by ID.
#
# Usage:
#   ./delete-ec2-instance.sh <aws-profile> <instance-id> [region]
# Examples:
#   ./delete-ec2-instance.sh admin-cli-sso i-0123456789abcdef0 us-east-2
#   DRY_RUN=0 ./delete-ec2-instance.sh admin-cli-sso i-0123456789abcdef0

set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 <aws-profile> <instance-id> [region]"
  exit 1
fi

PROFILE="$1"
INSTANCE_ID="$2"
REGION="${3:-$(aws configure get region --profile "$PROFILE" || true)}"
DRY="${DRY_RUN:-1}"

if [[ -z "${REGION:-}" ]]; then
  echo "❌ No region provided and no default region set for profile '$PROFILE'."
  echo "   Provide a region explicitly, e.g.: $0 $PROFILE $INSTANCE_ID us-east-2"
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "❌ jq is required but not installed. Please install jq and retry."
  exit 1
fi

echo "🔍 Using profile: $PROFILE"
echo "🌎 Region:       $REGION"
echo "🖥️  Instance ID:  $INSTANCE_ID"

# Look up basic info to confirm existence/visibility in this region
INFO_JSON=$(aws ec2 describe-instances \
  --instance-ids "$INSTANCE_ID" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query "Reservations[].Instances[]" \
  --output json 2>/dev/null || true)

# Bail if empty
if [[ -z "$INFO_JSON" || "$INFO_JSON" == "null" || "$INFO_JSON" == "[]" ]]; then
  echo "❌ Instance not found in region $REGION (or access denied)."
  exit 1
fi

STATE=$(echo "$INFO_JSON" | jq -r '.[0].State.Name // empty')
TYPE=$(echo  "$INFO_JSON" | jq -r '.[0].InstanceType // empty')
AZ=$(echo    "$INFO_JSON" | jq -r '.[0].Placement.AvailabilityZone // empty')
NAME=$(echo  "$INFO_JSON" | jq -r '.[0].Tags[]? | select(.Key=="Name") | .Value' | head -n1)

echo "Found:"
echo "  Name:  ${NAME:-<none>}"
echo "  Type:  ${TYPE:-unknown}"
echo "  State: ${STATE:-unknown}"
echo "  AZ:    ${AZ:-unknown}"
echo

if [[ "$STATE" == "terminated" ]]; then
  echo "⚠️  Instance is already terminated."
  exit 0
fi

if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN=1 (default): would terminate instance $INSTANCE_ID in $REGION"
  echo "   Set DRY_RUN=0 to actually perform the termination."
  exit 0
fi

echo "🗑️  Terminating instance..."
aws ec2 terminate-instances \
  --instance-ids "$INSTANCE_ID" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query 'TerminatingInstances[].CurrentState.Name' \
  --output text

echo "✅ Termination initiated for $INSTANCE_ID in $REGION"
