#!/bin/bash
# Update AWS infrastructure IPs in production

# Get VPC CIDR
VPC_ID=$(aws ec2 describe-instances --instance-ids $(ec2-metadata --instance-id | cut -d " " -f 2) \
    --query 'Reservations[0].Instances[0].VpcId' --output text)
    
VPC_CIDR=$(aws ec2 describe-vpcs --vpc-ids $VPC_ID \
    --query 'Vpcs[0].CidrBlock' --output text)

# Get NAT Gateway IPs
NAT_IPS=$(aws ec2 describe-nat-gateways --filter Name=vpc-id,Values=$VPC_ID \
    --query 'NatGateways[*].NatGatewayAddresses[0].PublicIp' --output text | tr '\t' ',')

# Update .env file (be careful with this in production)
echo "AWS_VPC_CIDR=$VPC_CIDR"
echo "AWS_NAT_GATEWAY_IPS=$NAT_IPS"

# Or export for Docker
#export AWS_VPC_CIDR=$VPC_CIDR
#export AWS_NAT_GATEWAY_IPS=$NAT_IPS
