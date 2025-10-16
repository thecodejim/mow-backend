#!/bin/bash
# vpc-teardown.sh
# Force-teardown of a VPC and its dependent network resources.
# Destroys (if present): ELB/ELBv2, VPC endpoints, NAT GWs, IGWs, ENIs (available),
# subnets, non-main route tables (disassociate), non-default NACLs, non-default SGs, then VPC.
#
# Usage:
#   ./vpc-teardown.sh <aws-profile> <region> <vpc-id>
#   DRY_RUN=0 ./vpc-teardown.sh admin-cli-sso us-east-2 vpc-0123abcd4567efgh8
#
# Safety:
# - Defaults to DRY_RUN=1 (preview).
# - Skips deleting the *default* VPC unless ALLOW_DEFAULT=1.
# - Will stop if instances or attached ENIs block deletion.

set -euo pipefail
if [[ $# -lt 3 ]]; then echo "Usage: $0 <profile> <region> <vpc-id>"; exit 1; fi
PROFILE="$1"; REGION="$2"; VPC_ID="$3"
DRY="${DRY_RUN:-1}"
ALLOW_DEFAULT="${ALLOW_DEFAULT:-0}"

echo "Profile: $PROFILE  Region: $REGION  VPC: $VPC_ID  DRY_RUN:$DRY  ALLOW_DEFAULT:$ALLOW_DEFAULT"

is_default=$(aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'Vpcs[0].IsDefault' --output text 2>/dev/null || echo "False")

if [[ "$is_default" == "True" && "$ALLOW_DEFAULT" != "1" ]]; then
  echo "⚠️  $VPC_ID is the DEFAULT VPC. Refusing to delete (set ALLOW_DEFAULT=1 to override)."
  exit 1
fi

# Helper to run or echo command
run() {
  if [[ "$DRY" != "0" ]]; then
    echo "DRY_RUN: $*"
  else
    eval "$@"
  fi
}

echo "1) Ensure no EC2 instances remain in this VPC..."
inst_ids=$(aws ec2 describe-instances --region "$REGION" --profile "$PROFILE" \
  --filters "Name=vpc-id,Values=$VPC_ID" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
if [[ -n "${inst_ids// /}" ]]; then
  echo "❌ Instances still exist in VPC: $inst_ids"
  echo "Terminate them first, then rerun."
  exit 1
fi

echo "2) Delete ELB/ELBv2 in this VPC..."
# ELBv2
for lb in $(aws elbv2 describe-load-balancers --region "$REGION" --profile "$PROFILE" \
  --query "LoadBalancers[?VpcId=='$VPC_ID'].LoadBalancerArn" --output text); do
  echo "  - delete ELBv2 $lb"
  run "aws elbv2 delete-load-balancer --load-balancer-arn '$lb' --region '$REGION' --profile '$PROFILE'"
done

# Classic ELB
for lb in $(aws elb describe-load-balancers --region "$REGION" --profile "$PROFILE" \
  --query "LoadBalancerDescriptions[?VPCId=='$VPC_ID'].LoadBalancerName" --output text 2>/dev/null || true); do
  echo "  - delete classic ELB $lb"
  run "aws elb delete-load-balancer --load-balancer-name '$lb' --region '$REGION' --profile '$PROFILE'"
done

echo "3) Delete VPC endpoints..."
ep_ids=$(aws ec2 describe-vpc-endpoints --region "$REGION" --profile "$PROFILE" \
  --filters "Name=vpc-id,Values=$VPC_ID" --query 'VpcEndpoints[].VpcEndpointId' --output text)
if [[ -n "${ep_ids// /}" ]]; then
  echo "  - delete endpoints: $ep_ids"
  run "aws ec2 delete-vpc-endpoints --vpc-endpoint-ids $ep_ids --region '$REGION' --profile '$PROFILE'"
fi

echo "4) Delete NAT gateways (these cost $$ while present)..."
for nat in $(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --query 'NatGateways[].NatGatewayId' --output text); do
  echo "  - delete NAT GW $nat"
  run "aws ec2 delete-nat-gateway --nat-gateway-id '$nat' --region '$REGION' --profile '$PROFILE'"
done

echo "5) Detach & delete Internet Gateways..."
for igw in $(aws ec2 describe-internet-gateways --region "$REGION" --profile "$PROFILE" \
  --filters "Name=attachment.vpc-id,Values=$VPC_ID" --query 'InternetGateways[].InternetGatewayId' --output text); do
  echo "  - detach IGW $igw"
  run "aws ec2 detach-internet-gateway --internet-gateway-id '$igw' --vpc-id '$VPC_ID' --region '$REGION' --profile '$PROFILE'"
  echo "  - delete IGW $igw"
  run "aws ec2 delete-internet-gateway --internet-gateway-id '$igw' --region '$REGION' --profile '$PROFILE'"
done

echo "6) Delete available ENIs (must be gone before subnets/VPC)..."
for eni in $(aws ec2 describe-network-interfaces --region "$REGION" --profile "$PROFILE" \
  --filters "Name=vpc-id,Values=$VPC_ID" "Name=status,Values=available" \
  --query 'NetworkInterfaces[].NetworkInterfaceId' --output text); do
  echo "  - delete ENI $eni"
  run "aws ec2 delete-network-interface --network-interface-id '$eni' --region '$REGION' --profile '$PROFILE'"
done

echo "7) Delete non-main route table associations, then non-main route tables..."
# Disassociate and delete non-main RTs
RT_JSON=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json)
for assoc in $(echo "$RT_JSON" | jq -r '.RouteTables[].Associations[]? | select(.Main!=true) | .RouteTableAssociationId'); do
  echo "  - disassociate route table assoc $assoc"
  run "aws ec2 disassociate-route-table --association-id '$assoc' --region '$REGION' --profile '$PROFILE'"
done
for rt in $(echo "$RT_JSON" | jq -r '.RouteTables[] | select(.Associations[]?.Main!=true) | .RouteTableId' | sort -u); do
  echo "  - delete route table $rt"
  run "aws ec2 delete-route-table --route-table-id '$rt' --region '$REGION' --profile '$PROFILE'"
done

echo "8) Delete non-default NACLs..."
for nacl in $(aws ec2 describe-network-acls --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" \
  --query 'NetworkAcls[?IsDefault==`false`].NetworkAclId' --output text); do
  echo "  - delete NACL $nacl"
  run "aws ec2 delete-network-acl --network-acl-id '$nacl' --region '$REGION' --profile '$PROFILE'"
done

echo "9) Delete subnets..."
for subnet in $(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --query 'Subnets[].SubnetId' --output text); do
  echo "  - delete subnet $subnet"
  run "aws ec2 delete-subnet --subnet-id '$subnet' --region '$REGION' --profile '$PROFILE'"
done

echo "10) Delete non-default security groups..."
for sg in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" \
  --query 'SecurityGroups[?GroupName!=`default`].GroupId' --output text); do
  echo "  - delete SG $sg"
  run "aws ec2 delete-security-group --group-id '$sg' --region '$REGION' --profile '$PROFILE'" || true
done

echo "11) Finally, delete the VPC..."
if [[ "$DRY" != "0" ]]; then
  echo "DRY_RUN: aws ec2 delete-vpc --vpc-id '$VPC_ID' --region '$REGION' --profile '$PROFILE'"
else
  aws ec2 delete-vpc --vpc-id "$VPC_ID" --region "$REGION" --profile "$PROFILE"
  echo "✅ VPC $VPC_ID deleted."
fi
