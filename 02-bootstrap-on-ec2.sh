#!/usr/bin/env bash
# Installs k3s, Helm, Crossplane, the AWS providers and the
# patch-and-transform function, stores the Crossplane IAM user's access key
# in Secret aws-creds and applies the ProviderConfig. Run on the EC2 server.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=00-config.env
source ./00-config.env
# shellcheck source=/dev/null
source ./generated.env

echo ">> 1/7 DNS: point systemd-resolved at the AWS resolver (fix from the POC)"
sudo mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nDNS=169.254.169.253\n' | sudo tee /etc/systemd/resolved.conf.d/aws.conf >/dev/null
sudo systemctl restart systemd-resolved

echo ">> 2/7 Base packages"
sudo apt-get update -y
sudo apt-get install -y curl jq gettext-base

echo ">> 3/7 k3s"
if ! command -v k3s >/dev/null 2>&1; then
  curl -sfL https://get.k3s.io | sh -s - --write-kubeconfig-mode 644 --disable traefik
fi
echo "   waiting for the node to register and be Ready..."
for _ in $(seq 1 60); do
  if kubectl get nodes 2>/dev/null | grep -q ' Ready'; then break; fi
  sleep 5
done
kubectl wait node --all --for=condition=Ready --timeout=300s
grep -q 'KUBECONFIG=/etc/rancher/k3s/k3s.yaml' ~/.bashrc || \
  echo 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml' >> ~/.bashrc

echo ">> 4/7 Helm"
if ! command -v helm >/dev/null 2>&1; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

echo ">> 5/7 Crossplane $CROSSPLANE_VERSION"
helm repo add crossplane-stable https://charts.crossplane.io/stable >/dev/null 2>&1 || true
helm repo update >/dev/null
helm upgrade --install crossplane crossplane-stable/crossplane \
  --namespace crossplane-system --create-namespace \
  --version "$CROSSPLANE_VERSION" --wait --timeout 10m

echo ">> 6/7 Providers and function"
cat <<EOF | kubectl apply -f -
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-aws-rds
spec:
  package: ${PROVIDER_REGISTRY}/provider-aws-rds:${PROVIDER_AWS_VERSION}
---
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-aws-ec2
spec:
  package: ${PROVIDER_REGISTRY}/provider-aws-ec2:${PROVIDER_AWS_VERSION}
---
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata:
  name: function-patch-and-transform
spec:
  package: ${FUNCTION_PT_PACKAGE}:${FUNCTION_PT_VERSION}
EOF
echo "   waiting for providers/functions to become Healthy (can take 5+ min)..."
kubectl wait provider.pkg.crossplane.io --all --for=condition=Healthy --timeout=15m
kubectl wait function.pkg.crossplane.io --all --for=condition=Healthy --timeout=10m
kubectl get providers,functions

echo ">> 7/7 AWS credentials for Crossplane (IAM user crossplane-poc-user)"
if kubectl -n crossplane-system get secret aws-creds >/dev/null 2>&1; then
  echo "   Secret aws-creds already exists - keeping it."
  echo "   (delete it with: kubectl -n crossplane-system delete secret aws-creds  and re-run to replace)"
else
  read -r -p "   AWS access key ID: " AK
  read -r -s -p "   AWS secret access key (hidden): " SK; echo
  AK=$(echo -n "$AK" | tr -d '[:space:]'); SK=$(echo -n "$SK" | tr -d '[:space:]')
  if [ "${#AK}" -ne 20 ] || [ "${#SK}" -ne 40 ]; then
    echo "ERROR: expected key ID length 20 and secret length 40, got ${#AK} and ${#SK}." >&2
    exit 1
  fi
  CREDS_FILE=$(mktemp); chmod 600 "$CREDS_FILE"
  printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' "$AK" "$SK" > "$CREDS_FILE"
  kubectl -n crossplane-system create secret generic aws-creds --from-file=creds="$CREDS_FILE"
  rm -f "$CREDS_FILE"; unset AK SK
fi
kubectl apply -f crossplane/providerconfig.yaml

echo ">> Bootstrap done. Next: ./03-install-platform.sh"
