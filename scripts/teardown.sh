#!/usr/bin/env bash
# Delete AnyGroup A2 stacks (reverse order) so nothing bills between sessions.
#   ./scripts/teardown.sh            delete every stack
#   ./scripts/teardown.sh app        delete one stack
# Empties the stack's S3 buckets first, since CloudFormation cannot delete non-empty buckets.
# Does not touch resources built by hand in the console.
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
PREFIX="anygroup"
ORDER=(feature app data network)

if [[ $# -gt 0 ]]; then
  stacks=("$@")
else
  stacks=("${ORDER[@]}")
fi

read -r -p "Delete stacks: ${stacks[*]} in $REGION? Type yes: " answer
[[ "$answer" == "yes" ]] || { echo "Cancelled."; exit 1; }

for s in "${stacks[@]}"; do
  name="$PREFIX-$s"
  if ! aws cloudformation describe-stacks --region "$REGION" --stack-name "$name" >/dev/null 2>&1; then
    echo "-- $name not found, skipping"
    continue
  fi

  buckets=$(aws cloudformation list-stack-resources --region "$REGION" --stack-name "$name" \
    --query "StackResourceSummaries[?ResourceType=='AWS::S3::Bucket'].PhysicalResourceId" --output text)
  for b in $buckets; do
    echo "   emptying s3://$b"
    aws s3 rm "s3://$b" --recursive --region "$REGION" >/dev/null
  done

  echo "== deleting $name"
  aws cloudformation delete-stack --region "$REGION" --stack-name "$name"
  aws cloudformation wait stack-delete-complete --region "$REGION" --stack-name "$name"
  echo "   deleted"
done
