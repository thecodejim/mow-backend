#!/bin/bash
# get-iam-global.sh
# Lists IAM SAML providers and virtual MFA devices (global, no regions).

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

SAML_OUT="iam-saml-providers.jsonl"
MFA_OUT="iam-virtual-mfa-devices.jsonl"
: > "$SAML_OUT"; : > "$MFA_OUT"

echo "→ IAM SAML providers"
aws iam list-saml-providers --profile "$PROFILE" --output json \
| jq -c '.SAMLProviderList[]' >> "$SAML_OUT" || true

echo "→ IAM virtual MFA devices"
aws iam list-virtual-mfa-devices --profile "$PROFILE" --output json \
| jq -c '.VirtualMFADevices[]' >> "$MFA_OUT" || true

echo "✅ Wrote $SAML_OUT, $MFA_OUT"
