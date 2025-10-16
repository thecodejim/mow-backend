#!/bin/bash
# get-rds-inventory.sh
# Lists RDS DB instances and snapshots across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

DB_OUT="rds-instances.jsonl"
SNAP_OUT="rds-snapshots.jsonl"
: > "$DB_OUT"; : > "$SNAP_OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ $r RDS instances"
  aws rds describe-db-instances --region "$r" --profile "$PROFILE" \
    --query 'DBInstances[].{Region:`'"$r"'`,Id:DBInstanceIdentifier,Engine:Engine,Status:DBInstanceStatus,Class:DBInstanceClass,MultiAZ:MultiAZ,Storage:AllocatedStorage,VpcId:DBSubnetGroup.VpcId,Endpoint:Endpoint.Address,Tags:TagList}' \
    --output json | jq -c '.[]' >> "$DB_OUT"

  echo "→ $r RDS snapshots"
  aws rds describe-db-snapshots --region "$r" --profile "$PROFILE" \
    --query 'DBSnapshots[].{Region:`'"$r"'`,SnapshotId:DBSnapshotIdentifier,DBInstanceId:DBInstanceIdentifier,Create:SnapshotCreateTime,Status:Status,StorageType:StorageType,Encrypted:Encrypted}' \
    --output json | jq -c '.[]' >> "$SNAP_OUT"
done

echo "✅ Wrote $DB_OUT, $SNAP_OUT"
