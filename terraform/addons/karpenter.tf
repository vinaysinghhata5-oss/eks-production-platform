# =============================== Karpenter ===============================
# Node autoscaling: when pods are Pending, Karpenter launches a right-sized EC2
# node in seconds; when nodes are empty/underused it consolidates them away.
#
# The managed node group stays as the fixed "system" capacity that runs
# Karpenter itself (the chart's affinity keeps Karpenter off nodes it manages).
# Everything Karpenter launches is bounded by the NodePool (instance types,
# capacity type, total CPU), so autoscaling can't turn into a surprise bill.

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "21.30.2"

  cluster_name = local.cluster_name

  # Controller credentials via EKS Pod Identity (same pattern as LBC / EBS CSI).
  create_pod_identity_association = true
  namespace                       = "kube-system"
  service_account                 = "karpenter"

  # Role for the nodes Karpenter launches (+ EC2_LINUX access entry so they can join).
  node_iam_role_use_name_prefix = false
  node_iam_role_name            = "${local.cluster_name}-karpenter-node"
  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }

  # SQS + EventBridge: Spot interruptions, rebalance, scheduled maintenance and
  # instance state changes, so Karpenter drains nodes before AWS takes them.
  enable_spot_termination = true

  tags = local.tags
}

# CRDs in their own release: Helm never upgrades CRDs that ship inside a chart's
# crds/ folder, so a separate chart keeps CRD upgrades in lock-step with Karpenter.
resource "helm_release" "karpenter_crd" {
  name       = "karpenter-crd"
  namespace  = "kube-system"
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter-crd"
  version    = var.karpenter_chart_version

  atomic          = true
  cleanup_on_fail = true
  wait            = true
}

resource "helm_release" "karpenter" {
  name       = "karpenter"
  namespace  = "kube-system"
  repository = "oci://public.ecr.aws/karpenter"
  chart      = "karpenter"
  version    = var.karpenter_chart_version
  skip_crds  = true # owned by karpenter_crd

  atomic          = true
  cleanup_on_fail = true
  wait            = true
  timeout         = 600

  values = [yamlencode({
    replicas = var.karpenter_replicas
    serviceAccount = {
      name = module.karpenter.service_account
    }
    settings = {
      clusterName       = local.cluster_name
      interruptionQueue = module.karpenter.queue_name
    }
    controller = {
      # Chart ships no requests; idle usage is tens of millicores.
      resources = {
        requests = { cpu = "50m", memory = "256Mi" }
        limits   = { memory = "512Mi" }
      }
    }
    serviceMonitor = { enabled = true } # karpenter_* metrics into Prometheus
  })]

  depends_on = [helm_release.karpenter_crd, module.karpenter, helm_release.kube_prometheus_stack]
}

# EC2NodeClass + NodePool, applied in the same run as the CRDs (a local chart
# avoids kubernetes_manifest's "CRD must exist at plan time" problem).
resource "helm_release" "karpenter_nodes" {
  name      = "karpenter-nodes"
  namespace = "kube-system"
  chart     = "${path.module}/charts/karpenter-nodes"

  atomic = true
  wait   = true

  values = [yamlencode({
    clusterName      = local.cluster_name
    nodeRole         = module.karpenter.node_iam_role_name
    amiAlias         = var.karpenter_ami_alias
    diskSize         = "${var.karpenter_node_disk_gb}Gi"
    instanceTypes    = var.karpenter_instance_types
    capacityTypes    = var.karpenter_capacity_types
    cpuLimit         = var.karpenter_cpu_limit
    expireAfter      = "720h"
    consolidateAfter = "2m"
    tags             = merge(local.tags, { "karpenter.sh/discovery" = local.cluster_name })
  })]

  depends_on = [helm_release.karpenter]
}
