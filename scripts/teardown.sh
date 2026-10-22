#!/usr/bin/env bash
# Tear down AnyGroup A2 so nothing bills between sessions.
#   ./scripts/teardown.sh                 delete all stacks (feature, app, data, network)
#   ./scripts/teardown.sh app             delete one stack
#   ./scripts/teardown.sh --vpc vpc-123   empty and delete a VPC no stack manages (e.g. a console build)
#   add --dry-run to any of these to see what would be deleted, without deleting
#
# Before deleting it reports console changes that are not saved in a template:
#   - stack resources edited in the console (CloudFormation drift detection)
#   - resources created in the console inside the stack VPC (no aws:cloudformation tag)
# Console-made VPC resources are deleted first, otherwise the VPC cannot be deleted.
# Resources outside a VPC (SNS, S3, Lambda, launch templates) are not swept: see whats-running.sh.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
PREFIX="anygroup"
ORDER=(feature app data network)
STACK_TAG="aws:cloudformation:stack-name"
TAGQ="Tags[?Key=='$STACK_TAG']|[0].Value"

DRY_RUN=0
VPC_MODE=""
requested=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --vpc) VPC_MODE="${2:?--vpc needs a VPC ID}"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    -*) echo "Unknown option: $1 (did you mean --vpc or --dry-run?)" >&2; exit 1 ;;
    *) requested+=("$1") ;;
  esac
  shift
done

aws_() { aws --region "$REGION" "$@"; }
ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT

# Retry a command that can fail while dependencies are still disappearing (DependencyViolation).
retry() {
  local n=0
  until "$@" 2>"$ERR"; do
    n=$((n + 1))
    if (( n >= 15 )); then cat "$ERR" >&2; return 1; fi
    sleep 10
  done
}

# ------------------------------------------------------------------ discovery
ASGS=() INSTANCES=() LBS=() TGS=() ENDPOINTS=() NATS=() NAT_EIPS=()
DB_REPLICAS=() DB_PRIMARIES=() DB_SUBNET_GROUPS=() SGS=() SUBNETS=() RTS=() NACLS=() IGWS=()

collect_vpc() {
  local v=$1 id owner extra arn zones s

  local vpc_subnets
  vpc_subnets=$(aws_ ec2 describe-subnets --filters "Name=vpc-id,Values=$v" --query 'Subnets[].SubnetId' --output text)

  while IFS=$'\t' read -r id zones owner; do
    [[ -z "$id" || "$owner" != "None" ]] && continue
    for s in ${zones//,/ }; do
      if grep -qw -- "$s" <<<"$vpc_subnets"; then ASGS+=("$id"); break; fi
    done
  done < <(aws_ autoscaling describe-auto-scaling-groups \
    --query "AutoScalingGroups[].[AutoScalingGroupName,VPCZoneIdentifier,$TAGQ]" --output text)

  # standalone instances only; ASG instances go with their ASG
  while IFS=$'\t' read -r id owner extra; do
    [[ -n "$id" && "$owner" == "None" && "$extra" == "None" ]] && INSTANCES+=("$id")
  done < <(aws_ ec2 describe-instances \
    --filters "Name=vpc-id,Values=$v" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query "Reservations[].Instances[].[InstanceId,$TAGQ,Tags[?Key=='aws:autoscaling:groupName']|[0].Value]" --output text)

  for arn in $(aws_ elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$v'].LoadBalancerArn" --output text); do
    owner=$(aws_ elbv2 describe-tags --resource-arns "$arn" --query "TagDescriptions[0].$TAGQ" --output text)
    [[ "$owner" == "None" ]] && LBS+=("$arn")
  done

  for arn in $(aws_ elbv2 describe-target-groups --query "TargetGroups[?VpcId=='$v'].TargetGroupArn" --output text); do
    owner=$(aws_ elbv2 describe-tags --resource-arns "$arn" --query "TagDescriptions[0].$TAGQ" --output text)
    [[ "$owner" == "None" ]] && TGS+=("$arn")
  done

  while IFS=$'\t' read -r id owner; do
    [[ -n "$id" && "$owner" == "None" ]] && ENDPOINTS+=("$id")
  done < <(aws_ ec2 describe-vpc-endpoints --filters "Name=vpc-id,Values=$v" \
    --query "VpcEndpoints[].[VpcEndpointId,$TAGQ]" --output text)

  while IFS=$'\t' read -r id owner extra; do
    [[ -z "$id" || "$owner" != "None" ]] && continue
    NATS+=("$id")
    if [[ "$extra" != "None" ]]; then
      owner=$(aws_ ec2 describe-addresses --allocation-ids "$extra" --query "Addresses[0].$TAGQ" --output text)
      [[ "$owner" == "None" ]] && NAT_EIPS+=("$extra")
    fi
  done < <(aws_ ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$v" "Name=state,Values=pending,available" \
    --query "NatGateways[].[NatGatewayId,$TAGQ,NatGatewayAddresses[0].AllocationId]" --output text)

  while IFS=$'\t' read -r id owner extra; do
    [[ -z "$id" || "$owner" != "None" ]] && continue
    if [[ "$extra" != "None" ]]; then DB_REPLICAS+=("$id"); else DB_PRIMARIES+=("$id"); fi
  done < <(aws_ rds describe-db-instances \
    --query "DBInstances[?DBSubnetGroup.VpcId=='$v'].[DBInstanceIdentifier,TagList[?Key=='$STACK_TAG']|[0].Value,ReadReplicaSourceDBInstanceIdentifier]" \
    --output text)

  while IFS=$'\t' read -r id arn; do
    [[ -z "$id" ]] && continue
    owner=$(aws_ rds list-tags-for-resource --resource-name "$arn" --query "TagList[?Key=='$STACK_TAG']|[0].Value" --output text)
    [[ "$owner" == "None" ]] && DB_SUBNET_GROUPS+=("$id")
  done < <(aws_ rds describe-db-subnet-groups \
    --query "DBSubnetGroups[?VpcId=='$v'].[DBSubnetGroupName,DBSubnetGroupArn]" --output text)

  while IFS=$'\t' read -r id owner; do
    [[ -n "$id" && "$owner" == "None" ]] && SGS+=("$id")
  done < <(aws_ ec2 describe-security-groups --filters "Name=vpc-id,Values=$v" \
    --query "SecurityGroups[?GroupName!='default'].[GroupId,$TAGQ]" --output text)

  while IFS=$'\t' read -r id owner; do
    [[ -n "$id" && "$owner" == "None" ]] && SUBNETS+=("$id")
  done < <(aws_ ec2 describe-subnets --filters "Name=vpc-id,Values=$v" \
    --query "Subnets[].[SubnetId,$TAGQ]" --output text)

  while IFS=$'\t' read -r id owner extra; do
    [[ -n "$id" && "$owner" == "None" && "$extra" == "0" ]] && RTS+=("$id")
  done < <(aws_ ec2 describe-route-tables --filters "Name=vpc-id,Values=$v" \
    --query "RouteTables[].[RouteTableId,$TAGQ,length(Associations[?Main==\`true\`])]" --output text)

  while IFS=$'\t' read -r id owner; do
    [[ -n "$id" && "$owner" == "None" ]] && NACLS+=("$id")
  done < <(aws_ ec2 describe-network-acls --filters "Name=vpc-id,Values=$v" \
    --query "NetworkAcls[?IsDefault==\`false\`].[NetworkAclId,$TAGQ]" --output text)

  while IFS=$'\t' read -r id owner; do
    [[ -n "$id" && "$owner" == "None" ]] && IGWS+=("$id")
  done < <(aws_ ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$v" \
    --query "InternetGateways[].[InternetGatewayId,$TAGQ]" --output text)
  return 0  # a false [[ ]] && ... as the last command would otherwise end the script under set -e
}

swept_count() {
  echo $(( ${#ASGS[@]} + ${#INSTANCES[@]} + ${#LBS[@]} + ${#TGS[@]} + ${#ENDPOINTS[@]} + ${#NATS[@]} + ${#NAT_EIPS[@]} \
    + ${#DB_REPLICAS[@]} + ${#DB_PRIMARIES[@]} + ${#DB_SUBNET_GROUPS[@]} + ${#SGS[@]} + ${#SUBNETS[@]} + ${#RTS[@]} \
    + ${#NACLS[@]} + ${#IGWS[@]} ))
}

show() {
  local label=$1; shift
  [[ $# -eq 0 ]] && return
  echo "   $label ($#):"
  printf '     %s\n' "$@"
}

report_sweep() {
  show "Auto Scaling groups (and their instances)" "${ASGS[@]}"
  show "EC2 instances" "${INSTANCES[@]}"
  show "Load balancers" "${LBS[@]##*:loadbalancer/}"
  show "Target groups" "${TGS[@]##*:targetgroup/}"
  show "RDS read replicas" "${DB_REPLICAS[@]}"
  show "RDS instances" "${DB_PRIMARIES[@]}"
  show "RDS subnet groups" "${DB_SUBNET_GROUPS[@]}"
  show "VPC endpoints" "${ENDPOINTS[@]}"
  show "NAT Gateways" "${NATS[@]}"
  show "Elastic IPs (from those NATs)" "${NAT_EIPS[@]}"
  show "Security groups" "${SGS[@]}"
  show "Subnets" "${SUBNETS[@]}"
  show "Route tables" "${RTS[@]}"
  show "Network ACLs" "${NACLS[@]}"
  show "Internet gateways" "${IGWS[@]}"
  return 0  # a false [[ ]] && ... as the last command would otherwise end the script under set -e
}

# ------------------------------------------------------------------ deletion (dependency order)
sweep_vpc() {
  local v=$1 id rule group egress assoc default_acl

  for id in "${ASGS[@]}"; do
    echo "   deleting ASG $id (terminates its instances)"
    aws_ autoscaling delete-auto-scaling-group --auto-scaling-group-name "$id" --force-delete
  done
  for id in "${ASGS[@]}"; do
    until [[ $(aws_ autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$id" \
      --query 'length(AutoScalingGroups)' --output text) == "0" ]]; do sleep 15; done
  done

  if (( ${#INSTANCES[@]} )); then
    echo "   terminating instances"
    aws_ ec2 terminate-instances --instance-ids "${INSTANCES[@]}" >/dev/null
    aws_ ec2 wait instance-terminated --instance-ids "${INSTANCES[@]}"
  fi

  if (( ${#LBS[@]} )); then
    for id in "${LBS[@]}"; do echo "   deleting load balancer ${id##*:loadbalancer/}"; aws_ elbv2 delete-load-balancer --load-balancer-arn "$id"; done
    aws_ elbv2 wait load-balancers-deleted --load-balancer-arns "${LBS[@]}"
  fi
  for id in "${TGS[@]}"; do
    echo "   deleting target group ${id##*:targetgroup/}"
    retry aws_ elbv2 delete-target-group --target-group-arn "$id"
  done

  for id in "${DB_REPLICAS[@]}" "${DB_PRIMARIES[@]}"; do
    echo "   deleting RDS instance $id (no final snapshot)"
    aws_ rds delete-db-instance --db-instance-identifier "$id" --skip-final-snapshot --delete-automated-backups >/dev/null
    aws_ rds wait db-instance-deleted --db-instance-identifier "$id"
  done
  for id in "${DB_SUBNET_GROUPS[@]}"; do
    echo "   deleting RDS subnet group $id"
    retry aws_ rds delete-db-subnet-group --db-subnet-group-name "$id"
  done

  if (( ${#ENDPOINTS[@]} )); then
    echo "   deleting VPC endpoints"
    aws_ ec2 delete-vpc-endpoints --vpc-endpoint-ids "${ENDPOINTS[@]}" >/dev/null
  fi

  for id in "${NATS[@]}"; do echo "   deleting NAT Gateway $id"; aws_ ec2 delete-nat-gateway --nat-gateway-id "$id" >/dev/null; done
  for id in "${NATS[@]}"; do
    until [[ $(aws_ ec2 describe-nat-gateways --nat-gateway-ids "$id" --query 'NatGateways[0].State' --output text) == "deleted" ]]; do sleep 10; done
  done
  for id in "${NAT_EIPS[@]}"; do echo "   releasing Elastic IP $id"; retry aws_ ec2 release-address --allocation-id "$id"; done

  # leftover detached network interfaces block subnet and SG deletion
  for id in $(aws_ ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$v" "Name=status,Values=available" \
      --query 'NetworkInterfaces[].NetworkInterfaceId' --output text); do
    echo "   deleting detached network interface $id"
    retry aws_ ec2 delete-network-interface --network-interface-id "$id"
  done

  # remove any rule (in any SG) that points at an SG we are deleting, then delete the SGs
  for id in "${SGS[@]}"; do
    while IFS=$'\t' read -r group rule egress; do
      [[ -z "$rule" ]] && continue
      if [[ "$egress" == "True" ]]; then
        aws_ ec2 revoke-security-group-egress --group-id "$group" --security-group-rule-ids "$rule" >/dev/null
      else
        aws_ ec2 revoke-security-group-ingress --group-id "$group" --security-group-rule-ids "$rule" >/dev/null
      fi
    done < <(aws_ ec2 describe-security-group-rules \
      --query "SecurityGroupRules[?ReferencedGroupInfo.GroupId=='$id'].[GroupId,SecurityGroupRuleId,IsEgress]" --output text)
  done
  for id in "${SGS[@]}"; do echo "   deleting security group $id"; retry aws_ ec2 delete-security-group --group-id "$id"; done

  for id in "${SUBNETS[@]}"; do echo "   deleting subnet $id"; retry aws_ ec2 delete-subnet --subnet-id "$id"; done

  for id in "${RTS[@]}"; do
    for assoc in $(aws_ ec2 describe-route-tables --route-table-ids "$id" \
        --query 'RouteTables[0].Associations[?SubnetId].RouteTableAssociationId' --output text); do
      aws_ ec2 disassociate-route-table --association-id "$assoc"
    done
    echo "   deleting route table $id"
    retry aws_ ec2 delete-route-table --route-table-id "$id"
  done

  if (( ${#NACLS[@]} )); then
    default_acl=$(aws_ ec2 describe-network-acls --filters "Name=vpc-id,Values=$v" "Name=default,Values=true" \
      --query 'NetworkAcls[0].NetworkAclId' --output text)
    for id in "${NACLS[@]}"; do
      for assoc in $(aws_ ec2 describe-network-acls --network-acl-ids "$id" \
          --query 'NetworkAcls[0].Associations[].NetworkAclAssociationId' --output text); do
        aws_ ec2 replace-network-acl-association --association-id "$assoc" --network-acl-id "$default_acl" >/dev/null
      done
      echo "   deleting network ACL $id"
      retry aws_ ec2 delete-network-acl --network-acl-id "$id"
    done
  fi

  for id in "${IGWS[@]}"; do
    echo "   detaching and deleting internet gateway $id"
    retry aws_ ec2 detach-internet-gateway --internet-gateway-id "$id" --vpc-id "$v"
    aws_ ec2 delete-internet-gateway --internet-gateway-id "$id"
  done
  return 0  # a false [[ ]] && ... as the last command would otherwise end the script under set -e
}

# ------------------------------------------------------------------ stack helpers
# True if the stack exists. Stops on any other AWS error (e.g. expired lab credentials)
# rather than reporting the stack as missing.
stack_exists() {
  local out
  if out=$(aws_ cloudformation describe-stacks --stack-name "$1" 2>&1 >/dev/null); then
    return 0
  fi
  if grep -q "does not exist" <<<"$out"; then
    return 1
  fi
  echo "AWS error while checking $1:" >&2
  echo "$out" >&2
  exit 1
}

drift_report() {
  local name=$1 id status lines
  if ! id=$(aws_ cloudformation detect-stack-drift --stack-name "$name" --query StackDriftDetectionId --output text 2>/dev/null); then
    echo "   $name: drift check unavailable"
    return
  fi
  for _ in $(seq 1 36); do
    status=$(aws_ cloudformation describe-stack-drift-detection-status --stack-drift-detection-id "$id" \
      --query DetectionStatus --output text)
    [[ "$status" != "DETECTION_IN_PROGRESS" ]] && break
    sleep 5
  done
  lines=$(aws_ cloudformation describe-stack-resource-drifts --stack-name "$name" \
    --stack-resource-drift-status-filters MODIFIED DELETED \
    --query "StackResourceDrifts[].[LogicalResourceId,ResourceType,StackResourceDriftStatus]" --output text)
  if [[ -n "$lines" ]]; then
    echo "   $name: edited in the console since deploy:"
    sed 's/^/     /' <<<"$lines"
  else
    echo "   $name: no console edits"
  fi
}

delete_stack() {
  local name=$1 b
  for b in $(aws_ cloudformation list-stack-resources --stack-name "$name" \
      --query "StackResourceSummaries[?ResourceType=='AWS::S3::Bucket'].PhysicalResourceId" --output text); do
    echo "   emptying s3://$b"
    aws_ s3 rm "s3://$b" --recursive >/dev/null
  done
  echo "== deleting stack $name"
  aws_ cloudformation delete-stack --stack-name "$name"
  if ! aws_ cloudformation wait stack-delete-complete --stack-name "$name"; then
    echo "   $name failed to delete. Check CloudFormation > $name > Events, fix, and run teardown again." >&2
    exit 1
  fi
  echo "   deleted"
}

confirm() {
  if (( DRY_RUN )); then echo; echo "Dry run: nothing deleted."; exit 0; fi
  echo
  read -r -p "$1 Type yes to continue: " answer
  [[ "$answer" == "yes" ]] || { echo "Cancelled."; exit 1; }
}

# ------------------------------------------------------------------ --vpc mode: delete a console-built VPC
if [[ -n "$VPC_MODE" ]]; then
  read -r is_default owner name < <(aws_ ec2 describe-vpcs --vpc-ids "$VPC_MODE" \
    --query "Vpcs[0].[IsDefault,$TAGQ,Tags[?Key=='Name']|[0].Value]" --output text)
  [[ "$is_default" == "True" ]] && { echo "Refusing: $VPC_MODE is the default VPC." >&2; exit 1; }
  [[ "$owner" != "None" ]] && { echo "Refusing: $VPC_MODE belongs to stack $owner. Use ./scripts/teardown.sh instead." >&2; exit 1; }

  echo "== VPC $VPC_MODE ($name) and everything in it:"
  collect_vpc "$VPC_MODE"
  report_sweep
  confirm "This deletes the VPC above and all its contents."
  sweep_vpc "$VPC_MODE"
  echo "   deleting VPC $VPC_MODE"
  retry aws_ ec2 delete-vpc --vpc-id "$VPC_MODE"
  echo "Done."
  exit 0
fi

# ------------------------------------------------------------------ stack mode
[[ ${#requested[@]} -eq 0 ]] && requested=("${ORDER[@]}")
stacks=()
for s in "${ORDER[@]}"; do
  for r in "${requested[@]}"; do [[ "$r" == "$s" ]] && stacks+=("$s"); done
done
for r in "${requested[@]}"; do
  [[ " ${ORDER[*]} " == *" $r "* ]] || stacks+=("$r")
done

present=()
for s in "${stacks[@]}"; do
  if stack_exists "$PREFIX-$s"; then present+=("$s"); else echo "-- $PREFIX-$s not found, skipping"; fi
done
(( ${#present[@]} )) || { echo "Nothing to delete."; exit 0; }

echo "== Stacks to delete: ${present[*]/#/$PREFIX-}"
echo
echo "== Console edits to stack resources (lost unless saved to a template):"
for s in "${present[@]}"; do drift_report "$PREFIX-$s"; done

stack_vpc=""
if [[ " ${present[*]} " == *" network "* ]]; then
  stack_vpc=$(aws_ cloudformation describe-stack-resources --stack-name "$PREFIX-network" \
    --query "StackResources[?ResourceType=='AWS::EC2::VPC'].PhysicalResourceId" --output text)
  echo
  echo "== Console-created resources in the stack VPC $stack_vpc (deleted first):"
  collect_vpc "$stack_vpc"
  if (( $(swept_count) )); then report_sweep; else echo "   none"; fi
else
  echo
  echo "Note: console-created VPC resources are only swept when the network stack is deleted."
fi

confirm "Console changes listed above will be lost."

if [[ -n "$stack_vpc" ]] && (( $(swept_count) )); then
  echo "== removing console-created resources"
  sweep_vpc "$stack_vpc"
fi
for s in "${present[@]}"; do delete_stack "$PREFIX-$s"; done
echo "Done."
