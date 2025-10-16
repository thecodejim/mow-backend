#!/bin/bash
# get-autoscaling.sh
# Lists Auto Scaling Groups, Launch Configs, and EC2 Launch Templates across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

ASG_OUT="autoscaling-groups.jsonl"
LC_OUT="launch-configs.jsonl"
LT_OUT="launch-templates.jsonl"
: > "$ASG_OUT"; : > "$LC_OUT"; : > "$LT_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")
for r in $REGIONS; do
  echo "→ $r ASGs"
  aws autoscaling describe-auto-scaling-groups --region "$r" --profile "$PROFILE" \
    --query 'AutoScalingGroups[].{Region:`'"$r"'`,Name:AutoScalingGroupName,Desired:DesiredCapacity,Min:MinSize,Max:MaxSize,VpcZoneIdentifier:VpcZoneIdentifier,LaunchConfig:LaunchConfigurationName,LaunchTemplate:LaunchTemplate.LaunchTemplateName}' \
    --output json | jq -c '.[]' >> "$ASG_OUT"

  echo "→ $r Launch Configs"
  aws autoscaling describe-launch-configurations --region "$r" --profile "$PROFILE" \
    --query 'LaunchConfigurations[].{Region:`'"$r"'`,Name:LaunchConfigurationName,ImageId:ImageId,InstanceType:InstanceType,Created:CreatedTime}' \
    --output json | jq -c '.[]' >> "$LC_OUT"

  echo "→ $r Launch Templates"
  aws ec2 describe-launch-templates --region "$r" --profile "$PROFILE" \
    --query 'LaunchTemplates[].{Region:`'"$r"'`,Name:LaunchTemplateName,Id:LaunchTemplateId,Created:CreateTime,Default:DefaultVersionNumber,Latest:LatestVersionNumber}' \
    --output json | jq -c '.[]' >> "$LT_OUT"
done
echo "✅ Wrote $ASG_OUT, $LC_OUT, $LT_OUT"
