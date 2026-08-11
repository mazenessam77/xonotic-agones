#!/usr/bin/env bash
# Opens UDP 7000-8000 (Agones' dynamic port range) from the internet to the
# EKS worker nodes. Managed node groups attach the cluster security group,
# so one rule on that SG covers every node.
set -euo pipefail

REGION="${REGION:-eu-central-1}"
CLUSTER="${CLUSTER:-xonotic}"

SG="$(aws eks describe-cluster \
  --name "$CLUSTER" \
  --region "$REGION" \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' \
  --output text)"

echo "Cluster security group: $SG"

aws ec2 authorize-security-group-ingress \
  --region "$REGION" \
  --group-id "$SG" \
  --protocol udp \
  --port 7000-8000 \
  --cidr 0.0.0.0/0 \
  || echo "Rule may already exist - that is fine."
