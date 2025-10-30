#!/usr/bin/env bash
# delete-ec2-instance.sh
# Terminates an EC2 instance by ID.
#
# Usage:
#   ./delete-ec2-instance.sh --profile admin-cli-sso --region us-east-1 <instance-id>
#   ./delete-ec2-instance.sh --region us-east-1 <instance-id>    # uses $AWS_PROFILE
#
# Examples:
#   ./delete-ec2-instance.sh --profile admin-cli-sso --region us-east-1 i-0123456789abcdef0
#   DRY_RUN=0 ./delete-ec2-instance.sh --profile admin-cli-sso --region us-east-1 i-0123456789abcdef0
#   AWS_PROFILE=admin-cli-sso ./delete-ec2-instance.sh --region us-east-1 i-0123456789abcdef0
#
# Notes:
#   - DRY_RUN defaults to 1 (no-op). Set DRY_RUN=0 to actually terminate.
#   - Both --region and instance ID are required.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }

usage() {
  cat <<'USAGE'
Usage:
  delete-ec2-instance.sh [--profile <name>] --region <region> <instance-id>

Options:
  --profile <name>     AWS CLI profile name (default: $AWS_PROFILE)
  --region <region>    AWS region (e.g., us-east-1)
  <instance-id>        EC2 instance ID to terminate

Environment:
  DRY_RUN=1 (default)  Dry run (no deletions)
  DRY_RUN=0            Actually terminate the instance

Examples:
  ./delete-ec2-instance.sh --profile admin-cli-sso --region us-east-1 i-0123456789abcdef0
  AWS_PROFILE=admin-cli-sso ./delete-ec2-instance.sh --region us-east-1 i-0123456789abcdef0
  DRY_RUN=0 ./delete-ec2-instance.sh --region us-west-2 i-0abc1234def567890
USAGE
  exit 1
}

need aws
need jq

# ---------------- Argument parsing ----------------
PROFILE="${AWS_PROFILE:-}"
REGION=""
INSTANCE_ID=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --region)  REGION="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *)
      if [[ -z "$INSTANCE_ID" ]]; then INSTANCE_ID="$1"; shift
      else echo "❌ Unexpected argument: $1"; usage; fi
      ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
[[ -n "$REGION" ]]  || { echo "❌ Region is required. Use --region <region>"; usage; }
[[ -n "$INSTANCE_ID" ]] || { echo "❌ Instance ID is required."; usage; }

DRY="${DRY_RUN:-1}"

echo "🔍 Using profile: $PROFILE"
echo "🌎 Region:       $REGION"
echo "🖥️  Instance ID:  $INSTANCE_ID"

# ---------------- Instance lookup ----------------
INFO_JSON="$(aws ec2 describe-instances \
  --instance-ids "$INSTANCE_ID" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query 'Reservations[].Instances[]' \
  --output json 2>/dev/null || true)"

if [[ -z "$INFO_JSON" || "$INFO_JSON" == "null" || "$INFO_JSON" == "[]" ]]; then
  echo "❌ Instance not found in region $REGION (or access denied)."
  exit 1
fi

STATE="$(echo "$INFO_JSON" | jq -r '.[0].State.Name // empty')"
TYPE="$( echo "$INFO_JSON" | jq -r '.[0].InstanceType // empty')"
AZ="$(   echo "$INFO_JSON" | jq -r '.[0].Placement.AvailabilityZone // empty')"
NAME="$( echo "$INFO_JSON" | jq -r '.[0].Tags[]? | select(.Key=="Name") | .Value' | head -n1)"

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

# ---------------- Dry run semantics ----------------
if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN=1 (default): would terminate instance $INSTANCE_ID in $REGION"
  echo "   Set DRY_RUN=0 to actually perform the termination."
  exit 0
fi

# ---------------- Terminate ----------------
echo "🗑️  Terminating instance..."
aws ec2 terminate-instances \
  --instance-ids "$INSTANCE_ID" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query 'TerminatingInstances[].CurrentState.Name' \
  --output text

echo "✅ Termination initiated for $INSTANCE_ID in $REGION"
