#!/usr/bin/env bash
# Deploy AnyGroup A2 stacks into the current Learner Lab account.
#   ./scripts/deploy.sh            deploy every stack that has a template, in order
#   ./scripts/deploy.sh network    deploy one stack
# Run from CloudShell (credentials come from the console session).
set -euo pipefail

REGION="${AWS_REGION:-us-east-1}"
PREFIX="anygroup"
ORDER=(network data app feature)

cd "$(dirname "$0")/.."

if [[ $# -gt 0 ]]; then
  stacks=("$@")
else
  stacks=("${ORDER[@]}")
fi

for s in "${stacks[@]}"; do
  tpl="templates/$s.yaml"
  if [[ ! -f "$tpl" ]]; then
    if [[ $# -gt 0 ]]; then
      echo "No template at $tpl" >&2
      exit 1
    fi
    echo "-- skipping $s (no $tpl yet)"
    continue
  fi

  echo "== deploying $PREFIX-$s from $tpl"
  aws cloudformation deploy \
    --region "$REGION" \
    --stack-name "$PREFIX-$s" \
    --template-file "$tpl" \
    --tags Project=anygroup-a2 \
    --no-fail-on-empty-changeset

  aws cloudformation describe-stacks \
    --region "$REGION" \
    --stack-name "$PREFIX-$s" \
    --query 'Stacks[0].Outputs' \
    --output table
done
