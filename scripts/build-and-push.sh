#!/usr/bin/env bash
# Builds the Xonotic server image for linux/amd64 (EKS nodes are x86_64,
# your Mac may be arm64) and pushes it to ECR, creating the repo if needed.
set -euo pipefail

REGION="${REGION:-eu-central-1}"
REPO="${REPO:-xonotic-server}"
TAG="${TAG:-0.1.0}"

ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
ECR="${ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com"

aws ecr describe-repositories --repository-names "$REPO" --region "$REGION" > /dev/null 2>&1 \
  || aws ecr create-repository --repository-name "$REPO" --region "$REGION" > /dev/null

aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "$ECR"

docker buildx build \
  --platform linux/amd64 \
  -t "${ECR}/${REPO}:${TAG}" \
  --push \
  "$(dirname "$0")/../xonotic-image"

echo
echo "Pushed: ${ECR}/${REPO}:${TAG}"
echo "Put this image URI into k8s/gameserver.yaml and k8s/fleet.yaml"
