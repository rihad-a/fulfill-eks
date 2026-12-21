# Project Fulfill EKS

This project deploys a **nine-service Order Fulfillment Platform** on **AWS EKS** using **Terraform**, **Docker**, **Kustomize**, **Helm**, **Argo CD** and **GitHub Actions**. Infrastructure, cluster add-ons and application releases are fully automated across three environments: **dev**, **staging** and **prod**.

The platform is a set of Go microservices (API gateway, orders, inventory, payments, shipping, notifications, a worker, a scheduler and an admin dashboard). PostgreSQL and Redis run in-cluster on encrypted persistent volumes, and services communicate asynchronously through **Amazon SQS** with a dead letter queue.

<br>

## Architecture Diagram

![AD](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/architecture-diagram.png)

<br>

## Key Components

- **Dockerisation**: Multi-stage Docker builds for all nine Go services, producing small static images.

- **Infrastructure as Code (IaC)**: Terraform provisions the VPC, EKS, IAM, SQS, Secrets Manager, S3 and KMS, with remote state in S3 and one root module per environment.

- **Node Autoscaling**: A managed node group across 3 AZs provides baseline capacity, and **Karpenter** adds and consolidates nodes on demand.

- **Ingress and TLS**: **Traefik** behind an AWS **NLB**, with **cert-manager** issuing Let's Encrypt certificates and **ExternalDNS** managing Route 53 records.

- **GitOps Deployment**: **Argo CD** with the App-of-Apps pattern. Dev auto-syncs; staging and prod application releases are synced manually.

- **CI/CD Pipeline**: GitHub Actions with OIDC (no long-lived AWS credentials). App and infra pipelines are separated and use separate IAM roles.

- **Secrets Management**: **External Secrets Operator** pulls secrets from AWS Secrets Manager into Kubernetes Secrets.

- **Stateful Workloads**: PostgreSQL and Redis on StatefulSets with encrypted gp3 volumes, volume snapshots and daily `pg_dump` backups to S3.

- **Event Bus**: SQS queue with a dead letter queue, consumed by the worker service.

- **Security Scanning**: Trivy scans every image before it is pushed to ECR.

- **Observability**: kube-prometheus-stack (Prometheus and Grafana).

<br>

## Directory Structure

```
./
├── .github/workflows/     # CI/CD pipelines
├── services/              # 9 Go microservices
├── terraform/
│   ├── bootstrap/         # state bucket, GitHub OIDC roles, Route 53 zone
│   └── deployment/        # VPC, EKS, SQS, Secrets Manager per environment
├── kubernetes/
│   ├── argocd/            # App-of-Apps per environment
│   ├── base/              # apps, Postgres, Redis, secrets, monitoring
│   ├── overlays/          # dev, staging, prod
│   └── helm/              # platform tool values
├── scripts/               # gitops-up.sh, gitops-down.sh, LocalStack init for Docker Compose
└── images/
```

<br>

## Prerequisites

### 1. Local Tools Installation

- **Terraform**: 1.14.3
- **AWS CLI**: v2, configured with AWS credentials
- **kubectl**: matching the cluster version (1.35)
- **Helm**: v3
- **Docker**: for local testing with Docker Compose
- **GitHub CLI** (`gh`): to look up the OIDC subject in Step 1

### 2. AWS Setup

- **AWS account** with admin access for the one-off bootstrap. Everything runs in **eu-west-2**, which is hard-coded in the Terraform providers, workflows and scripts.
- **GitHub OIDC provider** in IAM. The bootstrap reads it rather than creating it, so create it once per account if it does not exist:
  ```bash
  aws iam create-open-id-connect-provider \
    --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com
  ```

### 3. Cloudflare Setup

The main domain is on Cloudflare. The bootstrap creates a Route 53 hosted zone for a subdomain (`networking.<your-domain>`) and adds its NS records to Cloudflare, so Route 53 answers for everything under that subdomain.

- **Zone ID**: in the Cloudflare dashboard, open your domain. The **Zone ID** is on the Overview page, in the API section on the right. This goes in `domain_zone_id`.
- **API token**: My Profile → API Tokens → Create Token, with these permissions, limited to your domain's zone:
  - Zone → Zone → Read
  - Zone → DNS → Edit
- Export the token before running the bootstrap. The Cloudflare provider reads it from the environment:
  ```bash
  export CLOUDFLARE_API_TOKEN=<token>
  ```

### 4. Values to Change in a Clone

| What | Where |
|---|---|
| Repository URL `rihad-a/fulfill-eks` | every file in `kubernetes/argocd/` |
| Domain `networking.rihad.co.uk` | `terraform/deployment/environments/*/terraform.tfvars`, `kubernetes/overlays/*/kustomization.yaml`, and the `values-<env>.yaml` files for argocd, external_dns and kube_prometheus_stack in `kubernetes/helm/` |
| AWS account ID | ECR image names in `kubernetes/overlays/*/kustomization.yaml` |
| Subdomain name `networking` | the `cloudflare_dns_record` in `terraform/bootstrap/main.tf`, if you use a different subdomain |
| `Owner` tag | `aws_tags` in each `terraform.tfvars` |

The repository must be **public**, because Argo CD pulls from it without credentials. A private repository needs repository credentials added to Argo CD.

<br>

## Deployment Steps

### Step 1: Bootstrap

`terraform/bootstrap/terraform.tfvars` is git-ignored, so create it:

```hcl
aws_tags = {
  Project   = "eks-fulfill"
  Owner     = "<you>"
  Terraform = "true"
}

hosted_zone_name = "networking.<your-domain>"
domain_zone_id   = "<cloudflare-zone-id>"

github_app_role_name   = "fulfill-eks-github-app-role"
github_infra_role_name = "fulfill-eks-github-infra-role"

github_oidc_subject = "<sub-prefix>:*"
github_infra_oidc_subjects = [
  "<sub-prefix>:environment:dev",
  "<sub-prefix>:environment:staging",
  "<sub-prefix>:environment:prod",
]
```

`<sub-prefix>` must match the `sub` claim in your repository's OIDC tokens, or the roles cannot be assumed. Get it with:

```bash
gh api repos/<owner>/<repo>/actions/oidc/customization/sub
```

If `use_immutable_subject` is `true`, use the `sub_claim_prefix` it returns (`repo:<owner>@<owner-id>/<repo>@<repo-id>`). Otherwise use `repo:<owner>/<repo>`.

Then run it with local state, and keep the state file safe:

```bash
cd terraform/bootstrap
terraform init
terraform apply
```

This creates:
- S3 bucket for Terraform remote state, named `eks-fulfill-<account-id>`
- Route 53 hosted zone for the subdomain, with NS records in Cloudflare
- GitHub OIDC IAM roles: an **app role** (ECR push) and an **infra role** (Terraform), each trusted only by this repository
- A **permissions boundary** applied to every workload role Terraform creates

### Step 2: Configure GitHub

**GitHub App.** The pipeline uses an App, not a personal token, to push dev image tags to `main` and open promotion PRs.
1. Settings → Developer settings → GitHub Apps → New GitHub App. Turn off the webhook.
2. Repository permissions: **Contents** read and write, **Pull requests** read and write.
3. Create it, then **Install App** on this repository only.
4. Note the **Client ID** and generate a **private key** (`.pem`).

**Branch ruleset on `main`** (Settings → Rules → Rulesets):
- Restrict deletions and block force pushes
- Require a pull request before merging
- Require code scanning results (CodeQL)
- Bypass list: the GitHub App, so it can push the dev image tags directly

**Environments** (Settings → Environments): create `dev`, `staging` and `prod`. Add required reviewers on `prod`.

**Secrets and variables** (Settings → Secrets and variables → Actions):

| Name | Type | Value |
|---|---|---|
| `APP_ROLE_ARN` | Repository secret | `arn:aws:iam::<account-id>:role/<github_app_role_name>` |
| `INFRA_ROLE_ARN` | Repository secret | `arn:aws:iam::<account-id>:role/<github_infra_role_name>` |
| `BOT_PRIVATE_KEY` | Repository secret | full contents of the App's `.pem` file |
| `BOT_CLIENT_ID` | Repository variable | the App's Client ID |
| `AWS_ACCOUNT_ID` | Repository variable | your 12-digit account ID |
| `ECR_REGISTRY_NAME` | Repository variable | `fulfill-eks`, the prefix used in the overlay image names |
| `S3_BUCKET_NAME` | Repository variable | `eks-fulfill-<account-id>` from Step 1 |
| `TF_VAR_ADMIN_USER_ARN` | Environment secret (each env) | IAM user or role given cluster admin, e.g. `arn:aws:iam::<account-id>:user/<name>` |
| `TF_VAR_EKS_PUBLIC_ACCESS_CIDRS` | Environment secret (each env) | IPs allowed to reach the EKS API, as a list: `["203.0.113.10/32"]` |

### Step 3: Deploy Infrastructure

Run the **Terraform apply** workflow in GitHub Actions and choose the environment. It runs a plan job, then an apply job that applies the exact saved plan. Both jobs use the chosen GitHub Environment, so prod needs approval at each step.

### Step 4: Bootstrap GitOps

The EKS API endpoint is only reachable from the operator's IP, so this step runs from a terminal rather than CI:

```bash
./scripts/gitops-up.sh dev
```

This installs Argo CD with Helm and applies the root Application. Argo CD then installs everything else: Traefik, cert-manager, ExternalDNS, External Secrets, Karpenter, kube-prometheus-stack and the application overlay.

### Step 5: Application Updates

Push a change under `services/` to `main`. See [Deployment Pipeline](#deployment-pipeline) below.

<br>

## Cleanup

```bash
./scripts/gitops-down.sh dev
```

This deletes the applications and their PVCs, then the root Application, which removes Traefik and its NLB, and finally uninstalls Argo CD. Then run the **Terraform destroy** workflow for the same environment. The order matters: load balancers and EBS volumes created by Kubernetes must be gone before Terraform deletes the VPC.

<br>

## Architecture Decisions

**EKS layout.** One cluster per environment, across 3 AZs in eu-west-2. A managed node group (3 × t3.medium, one per AZ) gives baseline capacity that always exists for Karpenter, CoreDNS and Argo CD to run on. Karpenter adds on-demand nodes when pods are pending (t3/t3a.large in dev and staging, m/c large or xlarge in prod) and consolidates them when they are underutilised. Spot was not used, because Postgres, Redis and the scheduler cannot tolerate eviction and the saving at this scale is small.

**PostgreSQL and Redis as StatefulSets instead of RDS and ElastiCache.** This keeps the whole platform in one place, with one deployment model and no managed-database cost per environment. The trade-off is that backups, failover and upgrades are my responsibility. Both run as single replicas, so a restart of either is a short outage for the services that use it. For a production system with real customers, RDS Multi-AZ and ElastiCache with a replica would be the right choice.

**Kustomize for my manifests, Helm for third-party tools.** The application manifests are plain YAML with a `base` and three `overlays`. Environments differ only by image tags, hostnames, issuer and secret names, which Kustomize patches handle without templating. Third-party tools (Traefik, cert-manager, Karpenter, etc.) are installed from their upstream Helm charts with per-environment values files.

**SQS instead of Kafka.** SQS needs no operator, no brokers and no storage, and the services already use the AWS SDK. Redrive to a dead letter queue after 3 failed receives is built in. Kafka would give replay and ordering, which this workload does not need.

**EKS Pod Identity instead of IRSA.** Pod Identity is the AWS successor to IRSA. It needs no OIDC provider per cluster, and the role trust policy is the same for every cluster, so the same Terraform works in all three environments. Every workload that touches AWS has its own role (EBS CSI, External Secrets, ExternalDNS, Karpenter, the SQS services and the Postgres backup job), each with a least-privilege policy and the permissions boundary.

**One NAT Gateway instead of none.** The brief asks to avoid NAT where possible. VPC interface endpoints cover ECR, STS, Secrets Manager, SQS, EC2, EKS Auth and SSM, plus an S3 gateway endpoint, so all AWS API traffic stays inside the VPC. A NAT Gateway is still needed for traffic with no endpoint: GitHub and Helm repositories for Argo CD, public container registries, Let's Encrypt and the Route 53 API. I used a single NAT rather than one per AZ to save cost. If that AZ fails, outbound internet stops for the other AZs, but inbound traffic and all AWS API calls keep working.

**Traefik behind an NLB.** The NLB is created by the in-tree EKS cloud provider from the Traefik Service, so there is no AWS Load Balancer Controller to run. `externalTrafficPolicy: Local` keeps client IPs, so the API gateway rate limit of 100 requests a minute applies per user, not per node.

**ECR repositories created by the app pipeline.** The build job creates a repository per service on first push. This keeps adding a new service to a single code change, at the cost of ECR not being in Terraform state.

<br>

## Deployment Pipeline

**A developer pushes a change to `services/payment-service/`:**

1. **Build, push and promote** (`build_push_promote.yaml`) runs on the push to `main`.
2. **Identify changed services** uses a path filter, so only `payment-service` is built. The other eight are untouched.
3. **Build and push** builds the multi-stage image, scans it with Trivy, and pushes it to ECR tagged with the commit SHA. Authentication is OIDC to the **app role**, which can only push to ECR.
4. **Dev overlay push**: the GitHub App bot updates the image tag in `kubernetes/overlays/dev` with `yq` and pushes to `main`.
5. **Argo CD** auto-syncs `overlay-dev`. The Deployment rolls out one new pod at a time, and a pod only receives traffic once its readiness probe passes. If the new pods never become ready, the old ReplicaSet keeps serving.
6. **Promotion PRs**: the bot opens `[1/2] Promote <sha> to staging` and `[2/2] Promote <sha> to prod`, which copy the dev tags. They run the required CodeQL checks and are merged by hand.
7. After merging, `overlay-staging` and `overlay-prod` show **OutOfSync** in Argo CD and are synced manually.

**How app and infra stay apart.** The app pipeline ignores `kubernetes/**` and only touches images and overlays. Terraform runs only from the manual **Terraform apply/destroy** workflows, with a separate **infra role**. A push to the app can never change infrastructure, and an infra change never rebuilds images.

**Zero downtime and rollback.** Rolling updates replace one pod at a time, and a new pod only receives traffic once its readiness probe passes. A bad image therefore never takes traffic: its pods fail readiness, the rollout stalls, and the old pods keep serving. Rolling back is manual, and only the affected service changes, so a bad notification-service image does not touch the other eight:

- **Git (preferred)**: revert the image tag commit for that service in the overlay. Argo CD syncs it in dev; in staging and prod, sync the overlay app.
  ```bash
  git revert <commit>   # the "Update dev image tags" or "Promote" commit
  git push
  ```
- **Argo CD**: Application → History and Rollback → choose the previous revision. In dev, auto-sync with self-heal will put Git's version back, so use the Git revert there.
- **Kubernetes (emergency)**: `kubectl -n apps rollout undo deployment/notification-service`. Argo CD will show the app OutOfSync until Git is reverted to match.

Automatic rollback on failed health checks would need Argo Rollouts with analysis, which is listed under future work.

<br>

## Secrets Management

1. Terraform generates the Postgres password, JWT secret and Grafana admin password (`random_password`) and stores them with the connection details in one Secrets Manager secret per environment (`<env>-kubernetes-secrets`). The values never appear in Git or in plan output.
2. **External Secrets Operator** authenticates with Pod Identity and reads the secret through a `ClusterSecretStore`.
3. `ExternalSecret` resources create Kubernetes Secrets: `apps-external-secret` (database URL, JWT secret, SQS queue URL, region), `postgres-external-secret` and `grafana-admin`.
4. Pods read the values as environment variables with `secretKeyRef`.

**Rotation.** ExternalSecrets refresh every hour, so a new value in Secrets Manager reaches the Kubernetes Secret within an hour. Environment variables are only read at start-up, so the Deployments must be restarted (`kubectl rollout restart`) to pick it up, and the rollout strategy keeps this zero-downtime. A Postgres password rotation also needs `ALTER USER` on the database first. Stakater Reloader, or mounting secrets as files, would remove the manual restart.

<br>

## Storage

- **Storage class**: `ebs-sc`, the cluster default. gp3, **encrypted**, `WaitForFirstConsumer` so the volume is created in the same AZ as the pod, and volume expansion allowed.
- **PostgreSQL**: 20Gi PVC. **Redis**: 10Gi PVC with AOF persistence (`--appendonly yes`).
- **Snapshots**: a `VolumeSnapshotClass` (`<env>-ebs-vsc`, `deletionPolicy: Retain`) backed by the EBS CSI snapshot controller.
- **Logical backups**: a CronJob runs `pg_dump` daily at 17:00 UTC and streams it to a KMS-encrypted, versioned S3 bucket. A lifecycle rule deletes dumps after 30 days.

**Restore from a volume snapshot:**
```bash
kubectl apply -f - <<EOF
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: postgres-snap
  namespace: postgres
spec:
  volumeSnapshotClassName: <env>-ebs-vsc
  source:
    persistentVolumeClaimName: postgres-data-postgres-0
EOF
```
To restore, scale the StatefulSet to 0, create a PVC named `postgres-data-postgres-0` with `dataSource` pointing at the snapshot, and scale back to 1.

**Restore from S3:**
```bash
aws s3 cp s3://<bucket>/snapshots/<file>.dump - | \
  kubectl exec -i -n postgres postgres-0 -- pg_restore -U <user> -d <db> --clean
```

Snapshot and restore were tested on prod: a `VolumeSnapshot` of the Postgres volume was taken, restored, and the application data was intact.

**AZ failure.** An EBS volume lives in one AZ. If Postgres is rescheduled, `WaitForFirstConsumer` and the volume's node affinity keep it in its original AZ. If that whole AZ is down, Postgres cannot start until it returns, or until it is restored into another AZ from a snapshot or the S3 dump. This is the main reason to move to RDS Multi-AZ for real production.

<br>

## Scaling Strategy

- **Stateless services** (api-gateway, order, payment, inventory, shipping, notification, dashboard-api, worker): scaled by a **HorizontalPodAutoscaler on CPU** (target 70% of requests). Minimum 2 replicas each; maximum 6 for api-gateway, which takes all `/api` and `/auth` traffic, and 4 for the rest. Pods are spread across AZs with topology spread constraints and protected by PodDisruptionBudgets, so node drains never take a service fully down. `replicas` is left out of these Deployments so Argo CD does not fight the HPA.
- **Scheduler**: fixed at 1 replica with the `Recreate` strategy, so two copies never run the same cron job at the same time.
- **Postgres and Redis**: fixed at 1 replica.
- **Nodes**: Karpenter provisions capacity when pods are pending and consolidates idle nodes, within limits per environment.

CPU metrics come from the **metrics-server** EKS add-on, installed by Terraform. HPA adds pods, and when they no longer fit, Karpenter adds nodes. CPU is a weak signal for the worker, whose real load is the queue; KEDA scaling on SQS queue depth would be the next step there.

**What breaks first under load.** Postgres: a single instance shared by seven services, with no connection pooler. After that, Redis: it is a single instance, and if it becomes unreachable the API gateway disables rate limiting rather than failing requests.

<br>

## Database Migrations

Each service creates its own tables on start-up with `CREATE TABLE IF NOT EXISTS`. The first start creates them and later starts do nothing, so restarts and rolling updates are safe and there is no separate migration Job.

The limit is that this only creates missing tables. It does not change a table that already exists, so a new column needs a manual `ALTER TABLE`, and there are no down migrations. Changes are made in this order (expand and contract):
1. Add the new column, nullable or with a default, so the current code still works.
2. Deploy the services that use it, e.g. order-service, then dashboard-api.
3. Remove the old column in a later release, once nothing uses it.

Because the old code still works at each step, rolling back a service never needs a database rollback. A migration tool (golang-migrate or Atlas) run as an Argo CD PreSync hook would make these changes automatic.

<br>

## Things to Consider

- **Failed events**: the worker only deletes an SQS message after it is processed. A failure lets the visibility timeout expire, and after 3 receives the message moves to the DLQ (14-day retention) for inspection and redrive.
- **Payment declined**: payment-service rejects about 10% of charges by design. This was seen in testing: the order was cancelled, the inventory reservation released and a `payment_failed` notification sent, all through SQS events.
- **Payment service down for two minutes**: the worker cannot charge the order, so it releases the stock reservation and leaves the message on the queue to retry. With a 30-second visibility timeout and 3 receives, the message moves to the DLQ after about 90 seconds. The order stays pending and nothing is lost, but once payment-service is back the message must be redriven from the DLQ. A longer visibility timeout or more receives would let short outages recover on their own.
- **Spot**: only the stateless services tolerate eviction. Postgres, Redis and the scheduler must stay on on-demand.

<br>

## Trade-offs and Future Work

- **Single NAT Gateway** to save cost (see Architecture Decisions).
- **Kubernetes bootstrap runs from a terminal, not CI**, because the EKS API is restricted to the operator's IP. A private endpoint with a self-hosted runner in the VPC would move it into CI.
- **Trivy reports but does not block.** For this display project the scan runs with `exit-code: '0'`, so findings are shown in the pipeline without failing it. In a production environment this is switched to `exit-code: '1'` so CRITICAL and HIGH findings block the push.
- **Admin access entry uses an IAM user.** An IAM role would keep the username out of apply logs.
- **Future work**: Argo Rollouts for automatic rollback, KEDA for the worker, a read-only plan role, versioned Terraform modules, a Postgres connection pooler, Reloader for secret rotation, Velero for cluster backup, and OpenTelemetry tracing across the services.

<br>

## Local Testing

From the repository root:

```bash
docker compose up --build
```

This runs all nine services with Postgres, Redis and LocalStack (for SQS). The dashboard is at http://localhost:8000.

<br>

## Additional Resources

- [AWS EKS Documentation](https://docs.aws.amazon.com/eks/)
- [Karpenter Documentation](https://karpenter.sh/docs/)
- [Argo CD Documentation](https://argo-cd.readthedocs.io/)
- [Traefik Documentation](https://doc.traefik.io/traefik/)
- [External Secrets Operator](https://external-secrets.io/)
- [Terraform AWS Provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)

<br>

## Images & Video

<div align="center">

## Video

End-to-end order flow through the dashboard (create order, reserve inventory, payment, ship, deliver):

https://github.com/user-attachments/assets/b4526387-c55f-4378-8b51-f46438bb87c7

## Images

|SSL Certificate:|
|-------|
| ![SSL Certificate](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/ssl-certificate.png) |

|Argo CD:|
|-------|
| ![Argo CD](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/argocd.png) |

|Grafana:|
|-------|
| ![Grafana](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/grafana.png) |

|VPC Endpoints:|
|-------|
| ![VPC Endpoints](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/vpc-endpoints.png) |

|Build, Push and Promote Pipeline:|
|-------|
| ![Build Push Promote](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/build-push-promote-pipeline.png) |

|Terraform Plan and Apply Pipeline:|
|-------|
| ![Terraform Apply](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/terraform-plan-and-apply-pipeline.png) |

|Terraform Destroy Pipeline:|
|-------|
| ![Terraform Destroy](https://raw.githubusercontent.com/rihad-a/fulfill-eks/main/images/terraform-destroy-pipeline.png) |

</div>
