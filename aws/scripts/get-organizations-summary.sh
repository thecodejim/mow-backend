#!/bin/bash
# get-organizations-summary.sh
# Summarizes AWS Organizations roots and accounts (management + any members).

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

ROOTS_OUT="org-roots.jsonl"
ACCOUNTS_OUT="org-accounts.jsonl"
: > "$ROOTS_OUT"; : > "$ACCOUNTS_OUT"

echo "→ Organization roots"
aws organizations list-roots --profile "$PROFILE" --output json \
| jq -c '.Roots[]' >> "$ROOTS_OUT" || true

echo "→ Organization accounts"
aws organizations list-accounts --profile "$PROFILE" --output json \
| jq -c '.Accounts[]' >> "$ACCOUNTS_OUT" || true

echo "✅ Wrote $ROOTS_OUT, $ACCOUNTS_OUT"
