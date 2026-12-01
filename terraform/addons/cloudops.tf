# ============================ cloudops agent ============================
# Platform-owned half of the read-only Slack SRE agent (github.com/
# vinaysinghhata5-oss/cloudops). Argo CD deploys the workload from
# ecommerce-gitops/apps/cloudops; everything that grants ACCESS lives here so a
# GitOps commit can never widen what the agent may do:
#   namespace (PSA restricted) · read-only ClusterRole · read-only IAM role via
#   Pod Identity (explicit denies on data/secrets) · its credentials Secret

locals {
  cloudops_ns = "cloudops"
  cloudops_sa = "cloudops"
}

resource "kubernetes_namespace_v1" "cloudops" {
  metadata {
    name = local.cloudops_ns
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# --------------------------- Kubernetes RBAC -------------------------------
# get/list only. Deliberately absent: secrets, configmaps, pods/exec,
# pods/portforward, any write verb, and the Argo CD API (it reads Application CRs).
resource "kubernetes_cluster_role_v1" "cloudops_readonly" {
  metadata {
    name = "cloudops-readonly"
  }
  rule {
    api_groups = [""]
    resources  = ["pods", "pods/log", "events", "nodes", "namespaces", "services", "persistentvolumeclaims"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["deployments", "statefulsets", "daemonsets", "replicasets"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["batch"]
    resources  = ["jobs", "cronjobs"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["autoscaling"]
    resources  = ["horizontalpodautoscalers"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["ingresses", "networkpolicies"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["events.k8s.io"]
    resources  = ["events"]
    verbs      = ["get", "list"]
  }
  rule {
    api_groups = ["argoproj.io"]
    resources  = ["applications", "appprojects"]
    verbs      = ["get", "list"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "cloudops_readonly" {
  metadata {
    name = "cloudops-readonly"
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.cloudops_readonly.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.cloudops_sa
    namespace = kubernetes_namespace_v1.cloudops.metadata[0].name
  }
}

# ------------------------------ AWS IAM ------------------------------------
data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "cloudops_trust" {
  statement {
    sid     = "EksPodIdentity"
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
    # Confused-deputy protection: only Pod Identity for THIS cluster.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [data.aws_eks_cluster.this.arn]
    }
  }
}

data "aws_iam_policy_document" "cloudops_readonly" {
  statement {
    sid       = "CostRead"
    actions   = ["ce:GetCostAndUsage", "ce:GetCostForecast"]
    resources = ["*"]
  }
  # Describe/List APIs below don't support resource-level permissions, so "*" is required.
  statement {
    sid = "InventoryRead"
    actions = [
      "ec2:DescribeInstances", "ec2:DescribeNatGateways", "ec2:DescribeVolumes", "ec2:DescribeAddresses",
      "elasticloadbalancing:DescribeLoadBalancers", "eks:ListClusters",
    ]
    resources = ["*"]
  }
  # EKS reads are scoped to THIS cluster, its node groups and add-ons.
  statement {
    sid     = "ThisClusterRead"
    actions = ["eks:DescribeCluster", "eks:ListNodegroups", "eks:DescribeNodegroup", "eks:ListAddons", "eks:DescribeAddon"]
    resources = [
      data.aws_eks_cluster.this.arn,
      "arn:aws:eks:${var.region}:${data.aws_caller_identity.current.account_id}:nodegroup/${local.cluster_name}/*",
      "arn:aws:eks:${var.region}:${data.aws_caller_identity.current.account_id}:addon/${local.cluster_name}/*",
    ]
  }
  # Explicit denies win over any Allow attached later by mistake: the agent can
  # see that things exist, never read their data or credentials, never act.
  statement {
    sid    = "NeverReadDataOrSecrets"
    effect = "Deny"
    actions = [
      "secretsmanager:GetSecretValue", "ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath",
      "kms:Decrypt", "s3:GetObject", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan",
      "logs:GetLogEvents", "logs:FilterLogEvents", "ec2:GetPasswordData",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "NeverEscalate"
    effect    = "Deny"
    actions   = ["iam:*", "sts:AssumeRole", "organizations:*", "account:*"]
    resources = ["*"]
  }
}

resource "aws_iam_role" "cloudops" {
  name                 = "${local.cluster_name}-cloudops"
  description          = "cloudops Slack agent: read-only cost/inventory (EKS Pod Identity)"
  assume_role_policy   = data.aws_iam_policy_document.cloudops_trust.json
  max_session_duration = 3600
  tags                 = local.tags
}

resource "aws_iam_role_policy" "cloudops_readonly" {
  name   = "readonly"
  role   = aws_iam_role.cloudops.id
  policy = data.aws_iam_policy_document.cloudops_readonly.json
}

resource "aws_eks_pod_identity_association" "cloudops" {
  cluster_name    = local.cluster_name
  namespace       = kubernetes_namespace_v1.cloudops.metadata[0].name
  service_account = local.cloudops_sa
  role_arn        = aws_iam_role.cloudops.arn
  tags            = local.tags
}

# ---------------------------- Credentials ----------------------------------
# Values come from GitHub secrets via TF_VAR_* (sensitive: masked in plans).
# Argo CD never sees them; the Deployment reads this Secret with envFrom.
resource "kubernetes_secret_v1" "cloudops" {
  metadata {
    name      = "cloudops-secrets"
    namespace = kubernetes_namespace_v1.cloudops.metadata[0].name
  }
  data = {
    CLAUDE_CODE_OAUTH_TOKEN = var.claude_code_oauth_token
    SLACK_BOT_TOKEN         = var.cloudops_slack_bot_token
    SLACK_APP_TOKEN         = var.cloudops_slack_app_token
    ALERT_WEBHOOK_TOKEN     = random_password.cloudops_alert_webhook.result # same value Alertmanager sends
  }
}
