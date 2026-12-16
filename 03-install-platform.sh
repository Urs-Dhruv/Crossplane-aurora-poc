#!/usr/bin/env bash
# Installs the XRD (PostgresDatabase API) and renders + installs the
# Composition aurora-serverless-poc with this VPC's values. Also creates the
# developer namespace. Run on the EC2 server after 02-bootstrap-on-ec2.sh.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=00-config.env
source ./00-config.env
# shellcheck source=/dev/null
source ./generated.env
export AURORA_ENGINE_VERSION PROJECT_TAG

echo ">> XRD"
kubectl apply -f platform/xrd.yaml
kubectl wait xrd xpostgresdatabases.platform.example.com --for=condition=Established --timeout=120s

echo ">> Composition (rendered with region=$AWS_REGION vpc=$VPC_ID)"
mkdir -p rendered
# Only substitute our variables, leave anything else untouched
# shellcheck disable=SC2016
envsubst '${AWS_REGION} ${VPC_ID} ${SUBNET_IDS_YAML} ${EC2_SG_ID} ${AURORA_ENGINE_VERSION} ${PROJECT_TAG}' \
  < platform/composition.yaml > rendered/composition.yaml
kubectl apply -f rendered/composition.yaml

echo ">> Developer namespace"
kubectl apply -f dev/namespace.yaml

kubectl get xrd,composition
echo ">> Platform ready. Next: kubectl apply -f dev/claim.yaml"
