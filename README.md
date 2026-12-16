# Aurora PostgreSQL via Crossplane on AWS: POC kit

A developer applies one YAML file (`dev/claim.yaml`). Crossplane, running on
k3s on one EC2 server, then creates a private Aurora PostgreSQL Serverless v2
database. A sample Python app reads the credentials from Kubernetes Secrets
and stores notes in the database.

```
dev/claim.yaml (PostgresDatabase)
  → Composition aurora-serverless-poc
     → SecurityGroup + IngressRule(5432 from EC2 SG) + DBSubnetGroup
       + Aurora Cluster (16.15, 0–2 ACU, auto-pause 10 min) + ClusterInstance (db.serverless)
  → Secrets workday-db-conn / workday-db-master-password in team-workday
  → app/notes-app (Python) on NodePort 30080
```

## Files

| File | Purpose |
|---|---|
| `00-config.env` | Versions (Crossplane, providers, function, Aurora) and names |
| `01-generate-env-on-ec2.sh` | Detects region, VPC, subnets, EC2 security group, public IP → `generated.env` |
| `02-bootstrap-on-ec2.sh` | DNS fix, k3s, Helm, Crossplane, providers, function, `aws-creds` Secret, ProviderConfig |
| `03-install-platform.sh` | Installs the XRD, renders and installs the Composition, creates the namespace |
| `04-deploy-app.sh` | Deploys the Python notes app (ConfigMap from `app/app.py`, Deployment, NodePort) |
| `98-teardown-on-ec2.sh` | Deletes the app and the database, then waits until AWS is clean |
| `crossplane/providerconfig.yaml` | Tells Crossplane to use Secret `aws-creds` |
| `platform/xrd.yaml` | Defines the `PostgresDatabase` API and its parameters |
| `platform/composition.yaml` | Template mapping each request to the 5 AWS resources |
| `dev/namespace.yaml`, `dev/claim.yaml` | The developer's namespace and request |
| `app/app.py`, `app/notes-app.yaml` | Sample app and its Kubernetes manifests |
| `iam/crossplane-policy.json` | Permissions for IAM user `crossplane-poc-user` |
| `iam/ec2-role-policy.json` | Read-only permissions for EC2 role `crossplane-poc-ec2-role` |

## 1. AWS console setup (one time)

1. **IAM policy and role for the EC2 server.** Create policy `crossplane-poc-ec2-read` from
   `iam/ec2-role-policy.json`. Then create role `crossplane-poc-ec2-role` with trusted entity *EC2*
   and attach that policy.
2. **IAM user for Crossplane.** Create policy `crossplane-poc-policy` from
   `iam/crossplane-policy.json`. Then create user `crossplane-poc-user` with no console access,
   attach the policy, and create an access key (use case: *Application running outside AWS*).
   Keep the key ID and secret handy for step 4.
3. **EC2 instance.** Region us-east-1, Ubuntu 24.04, **t3.large** (t3.medium runs out of memory),
   30 GB gp3, default VPC, public IP on.
   - Security group: SSH 22 and TCP 30080 from **your IP only**.
   - Advanced details: IAM instance profile `crossplane-poc-ec2-role`, metadata IMDSv2 *required*,
     hop limit **2**.
4. **Budget alert.** $50/month, email at 80%.

## 2. On the EC2 server

```bash
# copy the kit up from your laptop
scp -r crossplane-aurora-poc ubuntu@<EC2-IP>:~/
ssh ubuntu@<EC2-IP>
cd ~/crossplane-aurora-poc && chmod +x *.sh

./01-generate-env-on-ec2.sh      # writes generated.env
./02-bootstrap-on-ec2.sh         # ~10 min; asks for the crossplane-poc-user access key
source 00-config.env             # sets KUBECONFIG for this shell
./03-install-platform.sh

kubectl apply -f dev/claim.yaml  # request the database (~15 min)
kubectl get postgresdatabase -n team-workday -w   # wait for READY=True and an ENDPOINT

./04-deploy-app.sh
```

## 3. Test it

| # | Check | Command | Expected |
|---|---|---|---|
| 1 | Providers healthy | `kubectl get providers,functions` | INSTALLED/HEALTHY True |
| 2 | Template | `kubectl get xrd,composition` | ESTABLISHED True; `aurora-serverless-poc` |
| 3 | AWS resources | `kubectl get managed` | 5 resources, SYNCED and READY True |
| 4 | Request | `kubectl get postgresdatabase -n team-workday` | READY True, ENDPOINT shown |
| 5 | Secrets | `kubectl describe secret workday-db-conn -n team-workday` | endpoint, port, reader_endpoint, master_username, attribute.master_password |
| 6 | App | `kubectl get pods -n team-workday` | notes-app 1/1 Running |
| 7 | DB check (laptop) | `curl http://<EC2-IP>:30080/dbcheck` | `{"db":"ok","version":"PostgreSQL 16.15 ..."}` |
| 8 | Write (laptop) | `curl -X POST http://<EC2-IP>:30080/notes -H 'Content-Type: application/json' -d '{"text":"hello"}'` | `{"id": 1, "text": "hello"}` |
| 9 | Read (laptop) | `curl http://<EC2-IP>:30080/notes` | the note with `created_at` |
| 10 | Data in Aurora | psql pod (below) | `SELECT * FROM notes` returns the row |
| 11 | Self-healing | RDS console: change backup retention 1 → 3 days | Crossplane reverts it to 1 within ~10 min |
| 12 | Auto-pause | Leave idle > 10 min | 0 ACU in the console; next request takes ~15 s |

Query Aurora directly (this puts the password into a temporary pod, so don't run it while sharing your screen):

```bash
kubectl run psql -n team-workday --rm -it --restart=Never \
  --image=public.ecr.aws/docker/library/postgres:16 \
  --env="PGPASSWORD=$(kubectl get secret workday-db-master-password -n team-workday -o jsonpath='{.data.password}' | base64 -d)" \
  --env="PGSSLMODE=require" \
  -- psql -h "$(kubectl get secret workday-db-conn -n team-workday -o jsonpath='{.data.endpoint}' | base64 -d)" \
     -U pgadmin -d postgres -c "SELECT * FROM notes;"
```

## Troubleshooting

| Symptom | Check / fix |
|---|---|
| Provider stuck not HEALTHY, image pull error | Older Upbound versions may need a login. Set `PROVIDER_REGISTRY="xpkg.crossplane.io/crossplane-contrib"` in `00-config.env` and re-run `02` |
| Server freezes while providers load | The instance is too small. Use t3.large |
| `static credentials are empty` | Recreate `aws-creds`: `kubectl -n crossplane-system delete secret aws-creds`, then re-run `02` |
| `Cannot find version ... for aurora-postgresql` | Use a version offered in your region: `aws rds describe-db-engine-versions --engine aurora-postgresql --query 'DBEngineVersions[].EngineVersion'` |
| Claim stays READY=False | `kubectl describe postgresdatabase workday-db -n team-workday`, then `kubectl get managed` and `kubectl describe <resource>` for the AWS error |
| App pod can't pull image / pip fails | DNS problem. `02` sets the AWS resolver; check with `resolvectl status` |
| App returns 500 right after idle | The database is waking up (~15 s). The app retries for 60 s, so try again |

## Teardown (order matters)

1. `./98-teardown-on-ec2.sh`, then wait until it reports that all managed resources are deleted.
2. RDS console: confirm that no cluster tagged `project=crossplane-poc` is left.
3. Terminate the EC2 instance, then delete its security group.
4. Delete role `crossplane-poc-ec2-role`, user `crossplane-poc-user` with its key, and both policies.

**Never terminate the EC2 first.** Aurora would keep running and billing with nothing managing it.
