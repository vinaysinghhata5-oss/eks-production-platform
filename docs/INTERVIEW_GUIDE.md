# Interview guide

## 60-second pitch
"I built an EKS platform with Terraform where nothing is clicked in the console and
no one holds AWS keys. GitHub Actions authenticates with OIDC. PRs get a read-only
plan posted as a comment, plus fmt/validate/tflint/checkov. Merging
applies the saved plan to dev, then promotes to prod behind environment approvals.
The platform installs the AWS Load Balancer Controller and EBS CSI driver (both on
EKS Pod Identity), Argo CD and Prometheus/Grafana. Applications are not pushed by
this pipeline: Argo CD pulls them from a separate GitOps repo, where a PostSync
smoke test checks every deploy."

## Likely questions

**How does the Load Balancer Controller create an ALB?**
It watches `Ingress` (class `alb`) objects. It finds subnets by the tags
`kubernetes.io/role/elb` (public) / `internal-elb` (private), creates the ALB,
listeners, target groups and SGs, and registers pod IPs (`target-type: ip`).
Its IAM permissions come from a Pod Identity association on its service account.

**Why `target-type: ip`?** Traffic goes ALB → pod directly (pods have VPC IPs via
the VPC CNI). No NodePort hop and no kube-proxy SNAT. Works with Fargate too.

**How does a PVC become an EBS volume?** The StatefulSet's PVC requests the `gp3`
StorageClass → the EBS CSI controller calls `CreateVolume` → the node plugin
attaches and mounts it. `WaitForFirstConsumer` delays creation until the pod is
scheduled, so the volume lands in the pod's AZ. (EBS is AZ-bound and that is the
#1 cause of "pod stuck Pending: volume node affinity conflict".)

**IRSA vs Pod Identity?** IRSA = IAM role trusts the cluster's OIDC provider,
with a condition on the service account; the SA gets annotated. Pod Identity = an
EKS-side association (cluster, namespace, SA → role) and the role trusts
`pods.eks.amazonaws.com`. No OIDC provider per cluster, roles reusable across clusters.

**Why two Terraform stacks?** Provider configuration depends on cluster outputs.
In one stack, first apply and cluster replacement break the helm/kubernetes
providers. Separate state also means a bad Helm change can't touch the VPC.

**How is state protected?** S3 + KMS + versioning (rollback), TLS-only policy,
public access blocked, S3 native locking (`use_lockfile`, no DynamoDB since
TF 1.10). The apply roles are denied from deleting the bucket or changing its policy.

**How do you stop someone deploying to prod from a feature branch?** The prod
apply role trusts only `sub = repo:<repo>:environment:prod`. GitHub only issues
that claim to jobs in the `prod` environment, which is restricted to `main` and
requires reviewers.

**What happens if the plan goes stale between approval and apply?** We apply the
saved plan file; Terraform rejects it if state changed. A concurrency group also
serialises deploys and never cancels a running apply.

**Why did teardown fail with "DependencyViolation" on the VPC?** The ALB/SGs
were created by the controller, not Terraform. You must delete Ingresses before
removing the controller. `destroy.yml` enforces that order.

**Node upgrades without downtime?** Bump `kubernetes_version` (control plane
first, one minor at a time), then managed node groups roll with
`max_unavailable_percentage = 33`. PDBs (`minAvailable: 1`) and
`maxUnavailable: 0` rollouts keep the app serving. Check deprecated APIs first.

**How does node autoscaling work?** Karpenter watches for Pending pods and
launches a right-sized EC2 node directly (no node-group/ASG round trip), usually
in under a minute; it consolidates empty or underused nodes away. Guardrails: the
NodePool allows only x86 free-plan types (`m7i-flex.large`, `c7i-flex.large`),
on-demand, and a 4-vCPU ceiling, so autoscaling can't become a surprise bill. The
AMI is pinned (`al2023@vYYYYMMDD`) and bumped by PR; nodes expire after 30 days.
Karpenter itself runs on the managed node group (never on nodes it manages), gets
AWS credentials via Pod Identity, and an SQS queue + EventBridge rules let it drain
nodes before Spot interruptions or maintenance. CRDs are a separate Helm release
because Helm never upgrades CRDs inside a chart.

**Gotcha: teardown.** Karpenter's instances aren't in Terraform state. `destroy`
deletes the NodePool and waits for NodeClaims to disappear (Karpenter terminates
them) before removing Karpenter, then terminates any tagged leftovers, otherwise
they keep billing and their ENIs block the VPC delete.

**What would you add next?** ExternalDNS + ACM for HTTPS, External Secrets
Operator, Kyverno admission policies + cosign image verification, private API
endpoint with self-hosted runners, and AWS Organizations with SCPs and per-env accounts.

## Trade-offs to own
- Public API endpoint (IAM-authenticated) so GitHub-hosted runners can reach it.
  In a company: private endpoint + self-hosted runners in the VPC.
- Apply role = AdministratorAccess fenced by deny guardrails. In a company:
  scoped policy + permissions boundary + SCPs.
- Single NAT in dev for cost; per-AZ in prod.
- Bootstrap state is local (chicken-and-egg); migrate into the bucket afterwards.
