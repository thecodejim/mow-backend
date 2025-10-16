#!/bin/bash
# get-ec2-network-details.sh
# Enumerates Subnets, RouteTables, NetworkAcls, DhcpOptions, and NetworkInterfaces across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

SUBNETS_OUT="ec2-subnets.jsonl"
RT_OUT="ec2-route-tables.jsonl"
NACL_OUT="ec2-network-acls.jsonl"
DHCP_OUT="ec2-dhcp-options.jsonl"
ENI_OUT="ec2-network-interfaces.jsonl"
: > "$SUBNETS_OUT"; : > "$RT_OUT"; : > "$NACL_OUT"; : > "$DHCP_OUT"; : > "$ENI_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ $r subnets"
  aws ec2 describe-subnets --region "$r" --profile "$PROFILE" \
    --query 'Subnets[].{Region:`'"$r"'`,SubnetId:SubnetId,VpcId:VpcId,Cidr:CidrBlock,Az:AvailabilityZone,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$SUBNETS_OUT"

  echo "→ $r route tables"
  aws ec2 describe-route-tables --region "$r" --profile "$PROFILE" \
    --query 'RouteTables[].{Region:`'"$r"'`,RouteTableId:RouteTableId,VpcId:VpcId,Associations:Associations,Routes:Routes,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$RT_OUT"

  echo "→ $r network ACLs"
  aws ec2 describe-network-acls --region "$r" --profile "$PROFILE" \
    --query 'NetworkAcls[].{Region:`'"$r"'`,NetworkAclId:NetworkAclId,VpcId:VpcId,Entries:Entries,Associations:Associations,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$NACL_OUT"

  echo "→ $r DHCP options"
  aws ec2 describe-dhcp-options --region "$r" --profile "$PROFILE" \
    --query 'DhcpOptions[].{Region:`'"$r"'`,DhcpOptionsId:DhcpOptionsId,Configs:DhcpConfigurations,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$DHCP_OUT"

  echo "→ $r network interfaces"
  aws ec2 describe-network-interfaces --region "$r" --profile "$PROFILE" \
    --query 'NetworkInterfaces[].{Region:`'"$r"'`,NetworkInterfaceId:NetworkInterfaceId,Status:Status,SubnetId:SubnetId,VpcId:VpcId,PrivateIp:PrivateIpAddress,Groups:Groups,Attachment:Attachment,Tags:TagSet}' \
    --output json | jq -c '.[]' >> "$ENI_OUT"
done

echo "✅ Wrote $SUBNETS_OUT, $RT_OUT, $NACL_OUT, $DHCP_OUT, $ENI_OUT"
