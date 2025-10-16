#!/bin/bash
# vpc-blockers.sh
# Show what still exists in a VPC (by VPC ID), so you know what will be removed.
# Usage: ./vpc-blockers.sh <aws-profile> <region> <vpc-id>

set -euo pipefail
if [[ $# -lt 3 ]]; then echo "Usage: $0 <profile> <region> <vpc-id>"; exit 1; fi
PROFILE="$1"; REGION="$2"; VPC_ID="$3"

echo "Profile: $PROFILE  Region: $REGION  VPC: $VPC_ID"

echo "VPC basic info:"
aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'Vpcs[0].{VpcId:VpcId,Cidr:CidrBlock,IsDefault:IsDefault,Tags:Tags}' --output table

echo
echo "Subnets:"
aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'Subnets[].{Id:SubnetId,Az:AvailabilityZone,Cidr:CidrBlock,Tags:Tags}' --output table || true

echo
echo "Route tables:"
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'RouteTables[].{Id:RouteTableId,Associations:Associations,Routes:Routes}' --output table || true

echo
echo "Network ACLs:"
aws ec2 describe-network-acls --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'NetworkAcls[].{Id:NetworkAclId,IsDefault:IsDefault}' --output table || true

echo
echo "Security groups:"
aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'SecurityGroups[].{Id:GroupId,Name:GroupName}' --output table || true

echo
echo "Internet gateways:"
aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'InternetGateways[].{Id:InternetGatewayId}' --output table || true

echo
echo "NAT gateways:"
aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'NatGateways[].{Id:NatGatewayId,State:State,Subnet:SubnetId}' --output table || true

echo
echo "VPC endpoints:"
aws ec2 describe-vpc-endpoints --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'VpcEndpoints[].{Id:VpcEndpointId,Service:ServiceName,State:State}' --output table || true

echo
echo "Network interfaces (ENIs):"
aws ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$VPC_ID" --region "$REGION" --profile "$PROFILE" \
  --query 'NetworkInterfaces[].{Id:NetworkInterfaceId,Status:Status,Subnet:SubnetId,Attachment:Attachment}' --output table || true

echo
echo "ELBv2 (ALB/NLB):"
aws elbv2 describe-load-balancers --region "$REGION" --profile "$PROFILE" \
  --query "LoadBalancers[?VpcId=='$VPC_ID'].{Name:LoadBalancerName,Type:Type,State:State.Code}" --output table || true

echo
echo "Classic ELB:"
aws elb describe-load-balancers --region "$REGION" --profile "$PROFILE" \
  --query "LoadBalancerDescriptions[?VPCId=='$VPC_ID'].{Name:LoadBalancerName}" --output table 2>/dev/null || true
