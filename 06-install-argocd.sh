#!/usr/bin/env bash
# Installs Argo CD and points it at deploy/team-workday in the GitHub repo.
# After this, any change pushed to that folder on main is applied to the
# cluster automatically, and Crossplane builds the AWS resources.
set -euo pipefail
cd "$(dirname "$0")"
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"

echo ">> 1/3 Installing Argo CD (stable release)"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
echo "   waiting for Argo CD to start (2-5 min)..."
kubectl -n argocd rollout status deployment/argocd-repo-server --timeout=10m
kubectl -n argocd rollout status deployment/argocd-server --timeout=10m
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=10m

echo ">> 2/3 Project (limits) and Application (repo watch)"
kubectl apply -f gitops/argocd-project.yaml
kubectl apply -f gitops/argocd-app.yaml

echo ">> 3/3 Status"
sleep 20
kubectl -n argocd get applications
echo
echo "Argo CD admin password:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
echo
echo "Open the UI from your laptop (see docs/GITOPS-ELASTICACHE.md, 'Argo CD UI')."
