#!/bin/bash
# get-lambda-and-logs.sh
# Lists Lambda functions and CloudWatch log groups across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

LAMBDA_OUT="lambda-functions.jsonl"
LOGS_OUT="cloudwatch-log-groups.jsonl"
: > "$LAMBDA_OUT"; : > "$LOGS_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ $r Lambda functions"
  aws lambda list-functions --region "$r" --profile "$PROFILE" \
    --query 'Functions[].{Region:`'"$r"'`,FunctionName:FunctionName,Runtime:Runtime,LastModified:LastModified,MemorySize:MemorySize,Timeout:Timeout,Role:Role,State:State}' \
    --output json | jq -c '.[]' >> "$LAMBDA_OUT"

  echo "→ $r CloudWatch Logs (log groups)"
  aws logs describe-log-groups --region "$r" --profile "$PROFILE" \
    --query 'logGroups[].{Region:`'"$r"'`,LogGroupName:logGroupName,Retention:retentionInDays,StoredBytes:storedBytes,CreationTime:creationTime,MetricFilterCount:metricFilterCount}' \
    --output json | jq -c '.[]' >> "$LOGS_OUT"
done

echo "✅ Wrote $LAMBDA_OUT, $LOGS_OUT"
