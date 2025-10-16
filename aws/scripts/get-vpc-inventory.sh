#!/bin/bash
# get-vpc-inventory.sh
# Lists VPCs, Internet Gateways, and NAT Gateways across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

VPCS_OUT="vpcs.jsonl"
IGW_OUT="internet-gateways.jsonl"
NATGW_OUT="nat-gateways.jsonl"
: > "$VPCS_OUT"; : > "$IGW_OUT"; : > "$NATGW_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ $r VPCs"
  aws ec2 describe-vpcs --region "$r" --profile "$PROFILE" \
    --query 'Vpcs[].{Region:`'"$r"'`,VpcId:VpcId,Cidr:CidrBlock,IsDefault:IsDefault,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$VPCS_OUT"

  echo "→ $r Internet Gateways"
  aws ec2 describe-internet-gateways --region "$r" --profile "$PROFILE" \
    --query 'InternetGateways[].{Region:`'"$r"'`,IgwId:InternetGatewayId,Attachments:Attachments,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$IGW_OUT"

  echo "→ $r NAT Gateways"
  aws ec2 describe-nat-gateways --region "$r" --profile "$PROFILE" \
    --query 'NatGateways[].{Region:`'"$r"'`,NatGatewayId:NatGatewayId,State:State,CreateTime:CreateTime,SubnetId:SubnetId,VpcId:VpcId,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$NATGW_OUT"
done

echo "✅ Wrote $VPCS_OUT, $IGW_OUT, $NATGW_OUT"
