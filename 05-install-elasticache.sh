#!/usr/bin/env bash
# Adds ElastiCache to the platform: provider-aws-elasticache, the RedisCache
# XRD and the Composition elasticache-redis-poc. Run on the EC2 server after
# 02/03. Needs generated.env from 01-generate-env-on-ec2.sh.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=00-config.env
source ./00-config.env
# shellcheck source=/dev/null
source ./generated.env

# Work with generated.env from either version of the kit
export SUBNET_IDS_YAML="${SUBNET_IDS_YAML:-${SUBNET_IDS_JSON:-}}"
export PROVIDER_REGISTRY="${PROVIDER_REGISTRY:-xpkg.upbound.io/upbound}"
export PROVIDER_AWS_VERSION PROJECT_TAG AWS_REGION VPC_ID EC2_SG_ID
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
[ -n "$SUBNET_IDS_YAML" ] || { echo "ERROR: no subnet list in generated.env (run 01 first)" >&2; exit 1; }

echo ">> 1/3 Provider provider-aws-elasticache ($PROVIDER_AWS_VERSION)"
# shellcheck disable=SC2016
envsubst '${PROVIDER_REGISTRY} ${PROVIDER_AWS_VERSION}' < crossplane/provider-elasticache.yaml | kubectl apply -f -
echo "   waiting until Healthy (can take 3-5 min)..."
kubectl wait provider.pkg.crossplane.io/provider-aws-elasticache --for=condition=Healthy --timeout=15m

echo ">> 2/3 XRD RedisCache"
kubectl apply -f platform/elasticache/xrd.yaml
kubectl wait xrd xrediscaches.platform.example.com --for=condition=Established --timeout=120s

echo ">> 3/3 Composition elasticache-redis-poc (region=$AWS_REGION vpc=$VPC_ID)"
mkdir -p rendered
# shellcheck disable=SC2016
envsubst '${AWS_REGION} ${VPC_ID} ${SUBNET_IDS_YAML} ${EC2_SG_ID} ${PROJECT_TAG}' \
  < platform/elasticache/composition.yaml > rendered/elasticache-composition.yaml
kubectl apply -f rendered/elasticache-composition.yaml

kubectl get providers
kubectl get xrd,composition
echo ">> ElastiCache platform ready. Next: ./06-install-argocd.sh"
