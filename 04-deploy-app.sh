#!/usr/bin/env bash
# Deploys the sample notes app: ConfigMap from app/app.py, then the
# Deployment + NodePort Service. Run after the claim shows READY=True.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=00-config.env
source ./00-config.env

kubectl -n "$DEV_NAMESPACE" create configmap notes-app-code \
  --from-file=app.py=app/app.py --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f app/notes-app.yaml
# Restart so a changed app.py is picked up
kubectl -n "$DEV_NAMESPACE" rollout restart deployment/notes-app
kubectl -n "$DEV_NAMESPACE" rollout status deployment/notes-app --timeout=300s

IP=$(grep EC2_PUBLIC_IP generated.env 2>/dev/null | cut -d'"' -f2 || true)
echo ">> App is up. From your laptop:"
echo "   curl http://${IP:-<EC2-IP>}:${APP_NODEPORT}/notes"
