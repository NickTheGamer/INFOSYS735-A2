#!/usr/bin/env bash
# List the resources that cost money while idle, so nothing is left running by accident.
set -uo pipefail

REGION="${AWS_REGION:-us-east-1}"

echo "== CloudFormation stacks"
aws cloudformation list-stacks --region "$REGION" \
  --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE UPDATE_ROLLBACK_COMPLETE ROLLBACK_COMPLETE \
  --query 'StackSummaries[].[StackName,StackStatus]' --output table

echo "== EC2 instances (running or stopped)"
aws ec2 describe-instances --region "$REGION" \
  --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,InstanceId,InstanceType,State.Name,Placement.AvailabilityZone]' \
  --output table

echo "== NAT Gateways"
aws ec2 describe-nat-gateways --region "$REGION" \
  --filter Name=state,Values=pending,available \
  --query 'NatGateways[].[Tags[?Key==`Name`]|[0].Value,NatGatewayId,State,SubnetId]' --output table

echo "== Elastic IPs"
aws ec2 describe-addresses --region "$REGION" \
  --query 'Addresses[].[Tags[?Key==`Name`]|[0].Value,PublicIp,AssociationId]' --output table

echo "== Load balancers"
aws elbv2 describe-load-balancers --region "$REGION" \
  --query 'LoadBalancers[].[LoadBalancerName,Scheme,State.Code]' --output table

echo "== RDS instances"
aws rds describe-db-instances --region "$REGION" \
  --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceClass,DBInstanceStatus,AvailabilityZone]' --output table
