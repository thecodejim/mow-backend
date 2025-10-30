#!/usr/bin/env bash
# ssm-put-param.sh
# Create/update a plain-text SSM Parameter Store value (type=String).
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
#
# Usage:
#   ./ssm-put-param.sh \
#     --region <region> \
#     --name <ssm-path> \
#     --value <value> \
#     [--profile <aws-profile>] \
#     [--overwrite 1|0]
#
# Examples:
#   ./ssm-put-param.sh --region us-east-1 --name /mow/backend/postgres/stage/POSTGRES_DB --value ok_db
#   DRY_RUN=0 ./ssm-put-param.sh --profile admin-cli-sso --region us-east-1 --name /app/dev/FOO --value bar
#
# Options:
#   --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
#   --region <region>  AWS region (required)
#   --name <path>      Full SSM parameter name (required)
#   --value <value>    Parameter value (required)
#   --overwrite 1|0    Pass --overwrite to aws (default: 1)
#   -h, --help         Show help

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-put-param.sh --region <region> --name <ssm-path> --value <value> [--profile <name>] [--overwrite 1|0]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --name <path>      Full SSM parameter name (required)
  --value <value>    Parameter value (required)
  --overwrite 1|0    Overwrite if exists (default: 1)
  -h, --help         Show this help

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Perform write
USAGE
  exit 1
}

need aws

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
NAME=""
VALUE=""
OVERWRITE="1"
DRY="${DRY_RUN:-1}"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)   PROFILE="${2-}"; shift 2 ;;
    --region)    REGION="${2-}"; shift 2 ;;
    --name)      NAME="${2-}"; shift 2 ;;
    --value)     VALUE="${2-}"; shift 2 ;;
    --overwrite) OVERWRITE="${2-}"; shift 2 ;;
    -h|--help)   usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

# Validation
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ -n "$NAME"   ]] || { echo "❌ --name is required."; usage; }
[[ -n "$VALUE"  ]] || { echo "❌ --value is required."; usage; }
[[ "$NAME" != /* ]] && echo "⚠️  Parameter names usually start with '/' (got: $NAME)"

echo "🧩 SSM put-parameter (String)"
echo "  • profile:   ${PROFILE:-<default>}"
echo "  • region:    $REGION"
echo "  • name:      $NAME"
echo "  • type:      String"
echo "  • value:     (redacted) length=${#VALUE}"
echo "  • overwrite: $OVERWRITE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to apply."

# Build AWS command
CMD=(aws ssm put-parameter --name "$NAME" --type "String" --value "$VALUE")
[[ "$OVERWRITE" == "1" ]] && CMD+=(--overwrite)
CMD+=(--region "$REGION")
[[ -n "$PROFILE" ]] && CMD=(aws --profile "$PROFILE" ssm put-parameter --name "$NAME" --type "String" --value "$VALUE" $([[ "$OVERWRITE" == "1" ]] && printf -- "--overwrite ") --region "$REGION")

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  # Print with redacted value for preview
  PREVIEW=(aws ssm put-parameter --name "$NAME" --type "String" --value "******")
  [[ "$OVERWRITE" == "1" ]] && PREVIEW+=(--overwrite)
  PREVIEW+=(--region "$REGION")
  [[ -n "$PROFILE" ]] && PREVIEW=(aws --profile "$PROFILE" ssm put-parameter --name "$NAME" --type "String" --value "******" $([[ "$OVERWRITE" == "1" ]] && printf -- "--overwrite ") --region "$REGION")
  printf '    %q ' "${PREVIEW[@]}"; echo
  exit 0
fi

echo "🚀 Writing parameter..."
set +e
"${CMD[@]}"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to put parameter ($STATUS)."
  exit $STATUS
fi

echo "✅ Parameter written: $NAME (type=String, overwrite=$OVERWRITE)"
