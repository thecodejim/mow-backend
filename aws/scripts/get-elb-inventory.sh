#!/bin/bash
# get-elb-inventory.sh
# Lists ELBv2 (ALB/NLB), target groups, and Classic ELBs across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

ELBV2_OUT="elbv2-load-balancers.jsonl"
TG_OUT="elbv2-target-groups.jsonl"
ELB_CLASSIC_OUT="elb-classic.jsonl"
: > "$ELBV2_OUT"; : > "$TG_OUT"; : > "$ELB_CLASSIC_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")
for r in $REGIONS; do
  echo "→ $r ELBv2"
  aws elbv2 describe-load-balancers --region "$r" --profile "$PROFILE" \
    --query 'LoadBalancers[].{Region:`'"$r"'`,Name:LoadBalancerName,Type:Type,Scheme:Scheme,DNS:DNSName,State:State.Code,VpcId:VpcId}' \
    --output json | jq -c '.[]' >> "$ELBV2_OUT"

  echo "→ $r Target Groups"
  aws elbv2 describe-target-groups --region "$r" --profile "$PROFILE" \
    --query 'TargetGroups[].{Region:`'"$r"'`,TargetGroupArn:TargetGroupArn,Name:TargetGroupName,Protocol:Protocol,Port:Port,VpcId:VpcId,TargetType:TargetType}' \
    --output json | jq -c '.[]' >> "$TG_OUT"

  echo "→ $r Classic ELBs"
  aws elb describe-load-balancers --region "$r" --profile "$PROFILE" \
    --query 'LoadBalancerDescriptions[].{Region:`'"$r"'`,Name:LoadBalancerName,DNS:DNSName,Scheme:Scheme,VpcId:VPCId,Subnets:Subnets,Instances:Instances}' \
    --output json 2>/dev/null | jq -c '.[]' >> "$ELB_CLASSIC_OUT" || true
done
echo "✅ Wrote $ELBV2_OUT, $TG_OUT, $ELB_CLASSIC_OUT"
