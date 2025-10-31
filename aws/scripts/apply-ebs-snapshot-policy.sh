#!/usr/bin/env bash
# apply-ebs-snapshot-policy.sh
# Create or update an Amazon DLM EBS snapshot policy targeting volumes by a tag you provide.
#
# Targets volumes with:  --target-tag-key <K>  --target-tag-value <V>
# Example: --target-tag-key Name --target-tag-value "mow-backend-ec2-stage-postgres-data"
#
# Policy:
#   - Daily snapshot at --time (UTC), default 03:00
#   - Retain last --retain N snapshots (default: 7)
#
# Usage:
#   ./apply-ebs-snapshot-policy.sh --profile admin-cli-sso --region us-east-1 --env stage \
#     --target-tag-key Name --target-tag-value "mow-backend-ec2-stage-postgres-data"
#
# Examples:
#   DRY_RUN=0 ./apply-ebs-snapshot-policy.sh --profile admin-cli-sso --region us-east-1 --env prod \
#     --retain 14 --time 02:30 \
#     --target-tag-key Name --target-tag-value "mow-backend-ec2-prod-postgres-data"
#
# Notes:
#   - DRY_RUN defaults to 1 (no-op). Set DRY_RUN=0 to actually create/update the policy.
#   - Requires IAM role for DLM: AWSDataLifecycleManagerDefaultRole (created if missing).
#   - Volumes must already have the target tag (the script does NOT tag volumes).

set -euo pipefail
export AWS_PAGER=""

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
need aws
need jq

usage() {
  cat <<'USAGE'
Usage:
  apply-ebs-snapshot-policy.sh [--profile <name>] --region <region> --env <stage|prod> \
    --target-tag-key <key> --target-tag-value <value> [--retain <N>] [--time <HH:MM>] [--project <name>] [--repo <url>]

Options:
  --profile <name>      AWS CLI profile (default: $AWS_PROFILE)
  --region <region>     AWS region (e.g., us-east-1)
  --env <name>          Environment: stage or prod
  --target-tag-key <K>  Volume tag key to match (e.g., Name)
  --target-tag-value <V>Volume tag value to match (e.g., mow-backend-ec2-stage-postgres-data)
  --retain <N>          Number of snapshots to retain (default: 7)
  --time <HH:MM>        Daily snapshot time (UTC, 24h) (default: 03:00)
  --project <name>      Project tag value (default: mow)
  --repo <url>          Repo URL tag (default: https://github.com/thecodejim/mow-backend)

Environment:
  DRY_RUN=1 (default)   Show what would happen
  DRY_RUN=0             Apply changes
USAGE
  exit 1
}

PROFILE="${AWS_PROFILE:-}"
REGION=""
ENV_NAME=""
TARGET_KEY=""
TARGET_VAL=""
RETAIN="7"
TIME_UTC="03:00"
PROJECT="mow"
REPO_URL="https://github.com/thecodejim/mow-backend"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)        PROFILE="${2-}"; shift 2 ;;
    --region)         REGION="${2-}"; shift 2 ;;
    --env)            ENV_NAME="${2-}"; shift 2 ;;
    --target-tag-key) TARGET_KEY="${2-}"; shift 2 ;;
    --target-tag-value) TARGET_VAL="${2-}"; shift 2 ;;
    --retain)         RETAIN="${2-}"; shift 2 ;;
    --time)           TIME_UTC="${2-}"; shift 2 ;;
    --project)        PROJECT="${2-}"; shift 2 ;;
    --repo)           REPO_URL="${2-}"; shift 2 ;;
    -h|--help)        usage ;;
    *) echo "❌ Unexpected arg: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]]     || { echo "❌ No profile provided and \$AWS_PROFILE not set."; usage; }
[[ -n "$REGION"  ]]     || { echo "❌ --region is required"; usage; }
[[ -n "$ENV_NAME" ]]    || { echo "❌ --env is required (stage|prod)"; usage; }
[[ "$ENV_NAME" =~ ^(stage|prod)$ ]] || { echo "❌ --env must be stage or prod"; usage; }
[[ -n "$TARGET_KEY" ]]  || { echo "❌ --target-tag-key is required"; usage; }
[[ -n "$TARGET_VAL" ]]  || { echo "❌ --target-tag-value is required"; usage; }
[[ "$TIME_UTC" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "❌ --time must be HH:MM (UTC)"; usage; }
[[ "$RETAIN" =~ ^[0-9]+$ ]] || { echo "❌ --retain must be an integer"; usage; }

DRY="${DRY_RUN:-1}"

echo "🔍 Using profile:   $PROFILE"
echo "🌎 Region:          $REGION"
echo "🌿 Env:             $ENV_NAME"
echo "🏷️  Target tag:      ${TARGET_KEY}=${TARGET_VAL}"
echo "⏱️  Snapshot time:    $TIME_UTC (UTC)"
echo "🧹 Retain:          $RETAIN snapshot(s)"
echo "📦 Project tag:     $PROJECT"
echo "🔗 Repo tag:        $REPO_URL"
echo "🧪 DRY_RUN:         ${DRY} (1=no-op, 0=apply)"
echo

aws_wrap(){ aws --profile "$PROFILE" --region "$REGION" "$@"; }

# Ensure DLM role exists
ROLE_NAME="AWSDataLifecycleManagerDefaultRole"
ROLE_ARN="$(aws_wrap iam get-role --role-name "$ROLE_NAME" --query 'Role.Arn' --output text 2>/dev/null || true)"

if [[ -z "$ROLE_ARN" || "$ROLE_ARN" == "None" ]]; then
  echo "ℹ️  Creating DLM role: $ROLE_NAME"
  TRUST='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"dlm.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
  if [[ "$DRY" != "0" ]]; then
    echo "💡 DRY_RUN: would create IAM role and attach policy service-role/AWSDataLifecycleManagerDefaultRole"
  else
    aws_wrap iam create-role --role-name "$ROLE_NAME" --assume-role-policy-document "$TRUST" >/dev/null
    aws_wrap iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerDefaultRole >/dev/null
  fi
  ROLE_ARN="$(aws_wrap iam get-role --role-name "$ROLE_NAME" --query 'Role.Arn' --output text)"
fi

DESC="mow backend ${ENV_NAME} postgres data snapshots daily 03 00 UTC keep ${RETAIN}"
TAGS_JSON=$(jq -n \
  --arg project "$PROJECT" \
  --arg env "$ENV_NAME" \
  --arg owner "james" \
  --arg managed "manual" \
  --arg cost "ops-aws-ec2" \
  --arg repo "$REPO_URL" \
  --arg version "backend@1.0.0" \
  '{
    "mow:project": $project,
    "mow:component": "backend",
    "mow:environment": $env,
    "mow:owner": "james",
    "mow:managed-by": "manual",
    "mow:cost-center": "ops-aws-ec2",
    "mow:repo": $repo,
    "mow:version": $version,
    "Name": ("mow-backend-ebs-snapshots-" + $env)
  }')

# PolicyDetails JSON (targets your provided tag)
POLICY_DETAILS=$(jq -n \
  --arg key "$TARGET_KEY" \
  --arg val "$TARGET_VAL" \
  --arg time "$TIME_UTC" \
  --argjson retain "$RETAIN" '
{
  "PolicyType": "EBS_SNAPSHOT_MANAGEMENT",
  "ResourceTypes": ["VOLUME"],
  "TargetTags": [{"Key": $key, "Value": $val}],
  "Schedules": [
    {
      "Name": ("Daily-Postgres-Backups-" + $val),
      "CopyTags": true,
      "CreateRule": { "Interval": 24, "IntervalUnit": "HOURS", "Times": [ $time ] },
      "RetainRule": { "Count": $retain }
    }
  ]
}')

# Try to find existing policy by matching both env + target tag value in Description and Name tag.
EXISTING_ID="$(aws_wrap dlm get-lifecycle-policies \
  --query 'Policies[?contains(Description, `'"$ENV_NAME"'`) && contains(Description, `snapshots`) ].PolicyId | [0]' \
  --output text 2>/dev/null || true)"

if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN: would $( [[ -n "$EXISTING_ID" && "$EXISTING_ID" != "None" ]] && echo "UPDATE" || echo "CREATE" ) DLM policy"
  echo "ExecutionRoleArn: $ROLE_ARN"
  echo "Description:      $DESC"
  echo "PolicyDetails:"
  echo "$POLICY_DETAILS" | jq .
  echo "Tags:"
  echo "$TAGS_JSON" | jq .
  exit 0
fi

if [[ -n "$EXISTING_ID" && "$EXISTING_ID" != "None" ]]; then
  echo "🛠️  Updating DLM policy: $EXISTING_ID"
  aws_wrap dlm update-lifecycle-policy \
    --policy-id "$EXISTING_ID" \
    --description "$DESC" \
    --state ENABLED \
    --execution-role-arn "$ROLE_ARN" \
    --policy-details "$POLICY_DETAILS" >/dev/null
  echo "✅ Updated policy: $EXISTING_ID"
else
  # ---------------- Create policy (fixed --tags) ----------------
  echo "🆕 Creating DLM policy..."
  aws_wrap dlm create-lifecycle-policy \
    --description "$DESC" \
    --state ENABLED \
    --execution-role-arn "$ROLE_ARN" \
    --policy-details "$POLICY_DETAILS" \
    --tags "$TAGS_JSON" >/dev/null
  echo "✅ Created policy"
fi
