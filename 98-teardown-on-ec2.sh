#!/usr/bin/env bash
# Deletes the sample app and the database request, then waits until
# Crossplane has removed every AWS resource. Run BEFORE terminating the EC2.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=00-config.env
source ./00-config.env

read -r -p "This deletes the Aurora database AND ITS DATA. Type 'yes' to continue: " OK
[ "$OK" = "yes" ] || { echo "Aborted."; exit 1; }

echo ">> Deleting the app"
kubectl delete -f app/notes-app.yaml --ignore-not-found
kubectl -n "$DEV_NAMESPACE" delete configmap notes-app-code --ignore-not-found

echo ">> Deleting the claim (database)"
kubectl delete -f dev/claim.yaml --ignore-not-found --wait=false

echo ">> Waiting for all managed AWS resources to be gone (often 10+ min)..."
for _ in $(seq 1 120); do
  LEFT=$(kubectl get managed -o name 2>/dev/null | wc -l)
  if [ "$LEFT" -eq 0 ]; then
    echo ">> All managed resources deleted."
    echo "   Now: check the RDS console for clusters tagged project=${PROJECT_TAG},"
    echo "   then terminate the EC2 instance and remove the IAM role/user/policies."
    exit 0
  fi
  echo "   $LEFT managed resource(s) remaining..."
  sleep 30
done
echo "Timed out. Check: kubectl get managed ; kubectl describe <resource>" >&2
exit 1
