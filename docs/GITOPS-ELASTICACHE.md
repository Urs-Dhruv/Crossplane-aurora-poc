# GitOps + ElastiCache add-on

Developers request infrastructure by committing YAML to `deploy/team-workday/` in this
repo. Argo CD (running on the k3s server) applies that folder to the cluster, and
Crossplane builds the AWS resources: Aurora PostgreSQL (`PostgresDatabase`) and
ElastiCache Redis (`RedisCache`).

```
git push (deploy/team-workday/*.yaml, branch main)
  → Argo CD on k3s (polls GitHub every ~3 min, project limited to team-workday + 2 kinds)
     → Crossplane claims PostgresDatabase / RedisCache
        → AWS: Aurora Serverless v2  +  ElastiCache Redis (cache.t4g.micro)
  → Secrets in team-workday: workday-db-conn, workday-db-master-password, workday-cache-conn
```

## New files

| File | Purpose |
|---|---|
| `crossplane/provider-elasticache.yaml` | Installs `provider-aws-elasticache` |
| `platform/elasticache/xrd.yaml` | Defines the `RedisCache` API (size, engineVersion) |
| `platform/elasticache/composition.yaml` | RedisCache → security group, 6379 ingress from EC2, cache subnet group, Redis replication group (1 node) |
| `deploy/team-workday/database.yaml` | Aurora request, managed by Argo CD |
| `deploy/team-workday/cache.yaml` | Redis request, managed by Argo CD |
| `gitops/argocd-project.yaml` | Argo CD limits: this repo, namespace team-workday, kinds PostgresDatabase and RedisCache only |
| `gitops/argocd-app.yaml` | Argo CD watches `deploy/team-workday` on `main`; selfHeal on, prune off |
| `05-install-elasticache.sh` | Installs the provider, XRD and Composition |
| `06-install-argocd.sh` | Installs Argo CD, the project and the application |
| `iam/crossplane-policy.json` | Adds ElastiCache permissions for `crossplane-poc-user` |
| `access/developer-access.yaml` | Optional read-only kubectl access for the developer |

This repo is public: never commit `aws-creds`, kubeconfig files, tokens or passwords.

## Setup (DevOps, once)

### 1. Update the IAM policy (AWS console)
IAM → Policies → `crossplane-poc-policy` → Edit → JSON → paste `iam/crossplane-policy.json` → Save.
This adds ElastiCache create/modify/delete/describe and the ElastiCache service-linked role.

### 2. Get the repo onto the server
```bash
ssh -i <key>.pem ubuntu@<EIP>
git clone https://github.com/Urs-Dhruv/crossplane-aurora-poc.git ~/crossplane-gitops
cp ~/crossplane-aurora-poc/generated.env ~/crossplane-gitops/      # reuse the detected VPC/subnets/SG
cd ~/crossplane-gitops && chmod +x *.sh
```

### 3. Add ElastiCache to the platform (~5 min)
```bash
./05-install-elasticache.sh
```
Check: `kubectl get providers` shows `provider-aws-elasticache` HEALTHY True;
`kubectl get xrd` shows `xrediscaches.platform.example.com` ESTABLISHED True.

### 4. Install Argo CD and connect the repo (~5 min)
```bash
./06-install-argocd.sh
```
The script prints the Argo CD admin password. Check:
```bash
kubectl -n argocd get applications
```
`team-workday-infra` shows SYNC STATUS `Synced`. Argo CD then applies `deploy/team-workday/`:
`workday-db` is adopted as is, and `workday-cache` starts being created.

### 5. Watch the cache come up (~10–15 min)
```bash
kubectl get rediscache -n team-workday -w        # wait for READY=True and an ENDPOINT
kubectl get secret workday-cache-conn -n team-workday -o jsonpath='{.data.endpoint}' | base64 -d; echo
```

### 6. Test Redis from inside the cluster
```bash
H=$(kubectl get secret workday-cache-conn -n team-workday -o jsonpath='{.data.endpoint}' | base64 -d)
kubectl run redis-cli -n team-workday --rm -it --restart=Never \
  --image=public.ecr.aws/docker/library/redis:7 -- redis-cli -h "$H" PING
```
Expected: `PONG`.

### 7. Protect the main branch (GitHub)
Settings → Branches → Add rule for `main` → require a pull request and 1 approval.
Whoever can merge to `main` can create and change AWS resources.

## Developer workflow

1. Edit a file in `deploy/team-workday/` (for example `size: medium` in `cache.yaml`, or
   `maxCapacity: 3` in `database.yaml`).
2. Open a pull request to `main`; after approval and merge, Argo CD applies it within ~3 minutes.
3. Check progress (with read-only kubectl access) or ask DevOps:
   `kubectl get postgresdatabase,rediscache -n team-workday`
4. To add another database or cache, add a new file with a new name; DevOps must add its
   Secret names to the developer's role in `access/developer-access.yaml`.

Deleting a file from Git does not delete the AWS resource (prune is off). Deletion is done
by DevOps: `kubectl delete rediscache workday-cache -n team-workday` after removing the file.

## Argo CD UI (optional)
On the server:
```bash
kubectl -n argocd port-forward svc/argocd-server 8443:443
```
On your laptop, in a second terminal:
```bash
ssh -i <key>.pem -L 8443:localhost:8443 ubuntu@<EIP>
```
Open https://localhost:8443, user `admin`, password from step 4. Accept the self-signed certificate.

## Notes
- ElastiCache does not pause: `cache.t4g.micro` runs 24×7 (about $12–15/month in us-east-1; check the
  AWS Pricing Calculator). The EC2 start/stop schedule does not stop it.
- Redis has no password and no in-transit encryption in this POC; it is reachable only from the
  k3s server's security group. Production: enable `transitEncryptionEnabled` and an auth token.
- Argo CD uses about 1 GB of memory; check `free -h` on the t3.large after install.
- Remove for good: delete the cache claim, wait until `kubectl get managed` has no elasticache
  resources, then `kubectl delete -f gitops/argocd-app.yaml` and `kubectl delete namespace argocd`.
