# eks-production-platform

Production-style Amazon EKS platform with Terraform and GitHub Actions:
**VPC → EKS → AWS Load Balancer Controller + EBS CSI driver → Argo CD + monitoring**;
workloads are delivered by Argo CD from the `ecommerce-gitops` repo, promoted
dev → prod through pull requests with no static AWS keys anywhere.

```mermaid
flowchart LR
  dev[Developer] -->|PR| gh[GitHub]
  gh -->|ci.yml: fmt, validate, tflint, checkov, plan| pr[PR plan comment]
  pr -->|review + merge| main[main]
  main -->|deploy.yml| d1[dev: cluster → addons]
  d1 -->|required reviewers| p1[prod: cluster → addons]
  gh -. OIDC, short-lived creds .-> aws[(AWS)]
```

```mermaid
flowchart TB
  subgraph VPC["VPC (2-3 AZs)"]
    subgraph pub[Public subnets]
      alb[ALB] ; nat[NAT GW]
    end
    subgraph priv[Private subnets]
      nodes[Managed node group\nAL2023, IMDSv2, gp3 root]
      web[app pods] ; redis[(redis + EBS gp3 PV)]
    end
    subgraph intra[Intra subnets]
      cp[EKS control-plane ENIs]
    end
  end
  internet((Internet)) --> alb -->|target-type ip| web
  lbc[AWS LB Controller] -.creates.-> alb
  ebs[EBS CSI driver] -.creates.-> redis
```

## Repository layout

| Path | What | Applied by |
|---|---|---|
| `bootstrap/` | S3 state bucket (KMS, versioned, TLS-only), GitHub OIDC, plan role, per-env apply roles with guardrails | You, once, locally |
| `terraform/cluster/` | VPC (flow logs, S3 endpoint, subnet tags), EKS (KMS secrets encryption, control-plane logs, access entries), managed node groups, addons: VPC CNI, CoreDNS, kube-proxy, Pod Identity agent, **EBS CSI driver** | CI |
| `terraform/addons/` | **AWS Load Balancer Controller** (Helm + Pod Identity), default **gp3 StorageClass**, metrics-server, **Argo CD** (+ root app-of-apps, webhook endpoint), **kube-prometheus-stack** (Prometheus, Alertmanager, Grafana), **Karpenter** (node autoscaling: EC2NodeClass + NodePool) | CI |
| `envs/<env>/` | `cluster.tfvars`, `addons.tfvars`, `backend.hcl` per environment | — |
| `.github/workflows/` | `ci` (PR), `deploy` (main), `destroy` (manual), `drift` (nightly) | — |

## Why it is built this way

- **Two stacks (cluster / addons).** Helm and Kubernetes providers need a running
  cluster. Keeping them out of the cluster stack avoids provider-config failures
  on first create and on cluster replacement, and limits blast radius.
- **OIDC, not access keys.** GitHub mints a short-lived token; AWS STS swaps it
  for 1-hour credentials. The trust policy pins the repo and, for apply roles,
  the GitHub *Environment*. Prod credentials exist only after a reviewer approves.
- **Plan read-only, apply gated.** PRs use a `ReadOnlyAccess` role. Deploys apply
  the **saved plan artifact**, so what gets applied is exactly what was reviewed.
- **Pod Identity over IRSA.** No per-role OIDC trust policies; the association
  lives in EKS. Used by the EBS CSI driver and the Load Balancer Controller.
- **Access entries (API mode)** instead of the `aws-auth` ConfigMap.
- **Security defaults:** KMS envelope encryption for Secrets, IMDSv2 with hop
  limit 1, encrypted gp3 volumes, default SG locked down, VPC flow logs, all
  control-plane log types, Pod Security Admission `restricted` on the app namespace.
- **Cost/HA knobs per env:** dev = 2 AZs + single NAT; prod = 3 AZs + NAT per AZ,
  deletion protection on the cluster.

## Setup (one time)

> Never commit or paste AWS access keys. The only time you use your own
> credentials is step 2, locally in your terminal (`aws configure` or SSO).

1. **Create the GitHub repo** and push this code.
2. **Bootstrap AWS** (admin credentials, local):
   ```bash
   cd bootstrap
   cp terraform.tfvars.example terraform.tfvars   # set github_org / github_repo
   # Account already has a GitHub OIDC provider? set create_github_oidc_provider = false
   # Repo uses immutable OIDC subjects? set github_owner_id / github_repo_id
   terraform init && terraform apply
   ```
3. **Configure GitHub** (Settings → Secrets and variables → Actions → *Variables*):

   | Scope | Variable | Value |
   |---|---|---|
   | Repository | `AWS_REGION` | `us-east-1` |
   | Repository | `TF_STATE_BUCKET` | output `state_bucket` |
   | Repository | `AWS_PLAN_ROLE_ARN` | output `plan_role_arn` |
   | Repository | `EKS_ADMIN_ARNS` | JSON list of your admin role/user ARNs, e.g. `["arn:aws:iam::123:user/me"]` |
   | Repository | `PROD_ENABLED` | `true` to include prod (leave unset on a lab account) |
   | Environment `dev` | `AWS_APPLY_ROLE_ARN` | output `apply_role_arns.dev` |
   | Environment `prod` | `AWS_APPLY_ROLE_ARN` | output `apply_role_arns.prod` + **required reviewers** + branch `main` only |

4. **Protect `main`:** require a PR, require the `lint & security scan` and plan checks.

## Day-to-day flow

```text
git checkout -b feat/bump-nodes      # change envs/dev/cluster.tfvars
git push && gh pr create             # CI: static checks + plan comment on the PR
# review the plan → merge
# deploy.yml: dev cluster → dev addons (Argo CD then syncs the apps)
#             prod … waits for approval at every apply
```

Access the cluster: `aws eks update-kubeconfig --region us-east-1 --name eksprod-dev`
(your ARN must be in `EKS_ADMIN_ARNS`).

## Argo CD and observability

| | Access |
|---|---|
| Argo CD UI | `kubectl -n argocd port-forward svc/argocd-server 8080:80`, then http://localhost:8080 (user `admin`, password: `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' \| base64 -d`) |
| Grafana | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` (user `admin`, password: `terraform -chdir=terraform/addons output -raw grafana_admin_password`) |
| Prometheus / Alertmanager | port-forward `svc/kube-prometheus-stack-prometheus 9090` / `svc/kube-prometheus-stack-alertmanager 9093` |
| GitHub webhook | GitOps repo → Settings → Webhooks: URL = output `argocd_webhook_url`, content type JSON, secret = output `argocd_webhook_secret`, push events |

Argo CD bootstraps itself: Terraform installs it and creates the `root` app-of-apps,
which syncs everything under `argocd/` in the GitOps repo. Only `/api/webhook` is
public; the UI stays private. Not yet done: SSO (needs an identity provider) and
HTTPS (needs a domain + ACM certificate).

## Teardown

Actions → **destroy** → choose env, type its name. Order: delete app (controllers
remove the ALB and EBS volumes) → destroy addons → destroy cluster/VPC. Prod has
EKS deletion protection; disable it via PR first.

Dev cost while running ≈ EKS $0.10/h + 2× m7i-flex.large + NAT + ALB ≈ **$0.35/h**.

See [docs/INTERVIEW_GUIDE.md](docs/INTERVIEW_GUIDE.md) for talking points and Q&A.
