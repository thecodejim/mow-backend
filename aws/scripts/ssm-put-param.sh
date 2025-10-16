#!/usr/bin/env bash
# ssm-put-param.sh
# Create/update a plain-text SSM Parameter Store value (type=String).
# DRY_RUN=1 (default) previews; DRY_RUN=0 performs the change.
#
# Usage:
#   ./ssm-put-param.sh <aws-profile> <region> <name> <value>
#
# Examples:
#   ./ssm-put-param.sh admin-cli-sso us-east-1 /mow_3_0/backend/postgres/stage/POSTGRES_DB ok_db
#   DRY_RUN=0 ./ssm-put-param.sh admin-cli-sso us-east-1 /app/dev/FOO bar

set -euo pipefail

if [[ $# -lt 4 ]]; then
  echo "Usage: $0 <aws-profile> <region> <name> <value>"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws

PROFILE="$1"
REGION="$2"
NAME="$3"
VALUE="$4"
DRY="${DRY_RUN:-1}"

echo "🧩 SSM put-parameter (String) using profile: $PROFILE, region: $REGION"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT write. Set DRY_RUN=0 to actually create/update."

# Basic validation hints
[[ -z "$NAME" ]] && { echo "❌ name cannot be empty"; exit 1; }
[[ "$NAME" != /* ]] && echo "⚠️ Parameter names typically start with '/' (got: $NAME)"

echo "📝 Effective request:"
echo "  • name:  $NAME"
echo "  • type:  String"
echo "  • value: (redacted preview) length=${#VALUE}"
echo "  • flags: --overwrite"

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would execute:"
  echo "    aws ssm put-parameter --name \"$NAME\" --type \"String\" --value \"******\" --overwrite --profile \"$PROFILE\" --region \"$REGION\""
  exit 0
fi

echo "🚀 Writing parameter..."
set +e
aws ssm put-parameter \
  --name "$NAME" \
  --type "String" \
  --value "$VALUE" \
  --overwrite \
  --profile "$PROFILE" \
  --region "$REGION"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to put parameter ($STATUS)."
  exit $STATUS
fi

echo "✅ Parameter written: $NAME (type=String, overwrite=on)"
