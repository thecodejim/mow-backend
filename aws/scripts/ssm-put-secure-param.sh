#!/usr/bin/env bash
# ssm-put-secure-param.sh
# Create/update an encrypted SSM Parameter Store value (type=SecureString).
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
# - Default KMS key is alias/aws/ssm unless overridden with --key-id.
#
# Usage:
#   ./ssm-put-secure-param.sh \
#     --region <region> \
#     --name <ssm-path> \
#     --value <value> \
#     [--profile <aws-profile>] \
#     [--key-id <kms-key-id-or-alias>] \
#     [--overwrite 1|0]
#
# Examples:
#   ./ssm-put-secure-param.sh --region us-east-1 --name /mow/backend/django/stage/SECRET_KEY --value REDACTED
#   DRY_RUN=0 ./ssm-put-secure-param.sh --profile admin-cli-sso --region us-east-1 --name /app/dev/API_TOKEN --value "s3cr3t" --key-id alias/myapp/ssm
#
# Options:
#   --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
#   --region <region>  AWS region (required)
#   --name <path>      Full SSM parameter name (required)
#   --value <value>    Parameter value (required)
#   --key-id <id>      KMS key id or alias (default: alias/aws/ssm)
#   --overwrite 1|0    Overwrite if exists (default: 1)
#   -h, --help         Show this help
#
# Env:
#   DRY_RUN=1 (default)  Preview only
#   DRY_RUN=0            Perform write

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-put-secure-param.sh --region <region> --name <ssm-path> --value <value> [--profile <name>] [--key-id <id>] [--overwrite 1|0]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --name <path>      Full SSM parameter name (required)
  --value <value>    Parameter value (required)
  --key-id <id>      KMS key id or alias (default: alias/aws/ssm)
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
KEY_ID="alias/aws/ssm"
OVERWRITE="1"
DRY="${DRY_RUN:-1}"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)   PROFILE="${2-}"; shift 2 ;;
    --region)    REGION="${2-}"; shift 2 ;;
    --name)      NAME="${2-}"; shift 2 ;;
    --value)     VALUE="${2-}"; shift 2 ;;
    --key-id)    KEY_ID="${2-}"; shift 2 ;;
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

echo "🧩 SSM put-parameter (SecureString)"
echo "  • profile:   ${PROFILE:-<default>}"
echo "  • region:    $REGION"
echo "  • name:      $NAME"
echo "  • type:      SecureString"
echo "  • value:     (redacted) length=${#VALUE}"
echo "  • key-id:    $KEY_ID"
echo "  • overwrite: $OVERWRITE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to apply."

# Build AWS command
CMD=(aws ssm put-parameter --name "$NAME" --type "SecureString" --value "$VALUE" --key-id "$KEY_ID")
[[ "$OVERWRITE" == "1" ]] && CMD+=(--overwrite)
CMD+=(--region "$REGION")
if [[ -n "$PROFILE" ]]; then
  CMD=(aws --profile "$PROFILE" ssm put-parameter --name "$NAME" --type "SecureString" --value "$VALUE" --key-id "$KEY_ID" $([[ "$OVERWRITE" == "1" ]] && printf -- "--overwrite ") --region "$REGION")
fi

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  PREVIEW=(aws ssm put-parameter --name "$NAME" --type "SecureString" --value "******" --key-id "$KEY_ID")
  [[ "$OVERWRITE" == "1" ]] && PREVIEW+=(--overwrite)
  PREVIEW+=(--region "$REGION")
  if [[ -n "$PROFILE" ]]; then
    PREVIEW=(aws --profile "$PROFILE" ssm put-parameter --name "$NAME" --type "SecureString" --value "******" --key-id "$KEY_ID" $([[ "$OVERWRITE" == "1" ]] && printf -- "--overwrite ") --region "$REGION")
  fi
  printf '    %q ' "${PREVIEW[@]}"; echo
  exit 0
fi

echo "🚀 Writing secure parameter..."
set +e
"${CMD[@]}"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to put secure parameter ($STATUS)."
  exit $STATUS
fi

echo "✅ Secure parameter written: $NAME (type=SecureString, key-id=$KEY_ID, overwrite=$OVERWRITE)"
