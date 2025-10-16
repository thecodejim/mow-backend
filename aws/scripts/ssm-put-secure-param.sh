#!/usr/bin/env bash
# ssm-put-secure-param.sh
# Create/update an encrypted SSM Parameter Store value (type=SecureString).
# DRY_RUN=1 (default) previews; DRY_RUN=0 performs the change.
#
# Usage:
#   ./ssm-put-secure-param.sh <aws-profile> <region> <name> <value> [--key-id <kms-key-id-or-alias>]
#
# Notes:
#   - Default KMS key is alias/aws/ssm unless overridden with --key-id.
#
# Examples:
#   ./ssm-put-secure-param.sh admin-cli-sso us-east-1 /mow_3_0/backend/django/stage/SECRET_KEY REDACTED
#   DRY_RUN=0 ./ssm-put-secure-param.sh admin-cli-sso us-east-1 /app/dev/API_TOKEN "s3cr3t" --key-id alias/myapp/ssm

set -euo pipefail

if [[ $# -lt 4 ]]; then
  echo "Usage: $0 <aws-profile> <region> <name> <value> [--key-id <kms-key-id-or-alias>]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws

PROFILE="$1"
REGION="$2"
NAME="$3"
VALUE="$4"
shift 4

KEY_ID="alias/aws/ssm"
while (( "$#" )); do
  case "$1" in
    --key-id)
      [[ -n "${2:-}" ]] || { echo "❌ --key-id requires a value"; exit 1; }
      KEY_ID="$2"; shift 2;;
    *)
      echo "❌ Unknown option: $1"; exit 1;;
  esac
done

DRY="${DRY_RUN:-1}"

echo "🧩 SSM put-parameter (SecureString) using profile: $PROFILE, region: $REGION"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT write. Set DRY_RUN=0 to actually create/update."

# Basic validation hints
[[ -z "$NAME" ]] && { echo "❌ name cannot be empty"; exit 1; }
[[ "$NAME" != /* ]] && echo "⚠️ Parameter names typically start with '/' (got: $NAME)"

echo "📝 Effective request:"
echo "  • name:   $NAME"
echo "  • type:   SecureString"
echo "  • value:  (redacted preview) length=${#VALUE}"
echo "  • key-id: $KEY_ID"
echo "  • flags:  --overwrite"

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  echo "    aws ssm put-parameter --name \"$NAME\" --type \"SecureString\" --value \"******\" --key-id \"$KEY_ID\" --overwrite --profile \"$PROFILE\" --region \"$REGION\""
  exit 0
fi

echo "🚀 Writing secure parameter..."
set +e
aws ssm put-parameter \
  --name "$NAME" \
  --type "SecureString" \
  --value "$VALUE" \
  --key-id "$KEY_ID" \
  --overwrite \
  --profile "$PROFILE" \
  --region "$REGION"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to put secure parameter ($STATUS)."
  exit $STATUS
fi

echo "✅ Secure parameter written: $NAME (type=SecureString, key-id=$KEY_ID, overwrite=on)"
