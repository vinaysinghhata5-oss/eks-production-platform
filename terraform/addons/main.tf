locals {
  cluster_name = "${var.project}-${var.environment}"

  tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    Stack       = "addons"
  }
}

# Looked up by name rather than terraform_remote_state: the stacks share a
# naming contract, not each other's state files.
data "aws_eks_cluster" "this" {
  name = local.cluster_name
}

# ======================= AWS Load Balancer Controller =======================
# Turns Ingress objects into ALBs and Service type=LoadBalancer into NLBs.

module "lb_controller_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name                            = "${local.cluster_name}-aws-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    controller = {
      cluster_name    = local.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

resource "helm_release" "aws_load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  namespace  = "kube-system"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = var.lb_controller_chart_version

  atomic          = true # roll back automatically if the release fails
  cleanup_on_fail = true
  wait            = true
  timeout         = 600

  # vpcId/region set explicitly: IMDS hop limit 1 means pods can't discover them.
  values = [yamlencode({
    clusterName  = local.cluster_name
    region       = var.region
    vpcId        = data.aws_eks_cluster.this.vpc_config[0].vpc_id
    replicaCount = var.lb_controller_replicas
    serviceAccount = {
      create = true
      name   = "aws-load-balancer-controller"
    }
    podDisruptionBudget = { maxUnavailable = 1 }
    # Spread replicas across AZs so losing one AZ doesn't stop ingress reconciliation.
    topologySpreadConstraints = [{
      maxSkew           = 1
      topologyKey       = "topology.kubernetes.io/zone"
      whenUnsatisfiable = "ScheduleAnyway"
      labelSelector = {
        matchLabels = { "app.kubernetes.io/name" = "aws-load-balancer-controller" }
      }
    }]
    resources = {
      requests = { cpu = "50m", memory = "128Mi" } # cpu: peak ~2m measured
      limits   = { memory = "256Mi" }
    }
  })]

  # Pod Identity must exist before the pods start, or they boot without credentials.
  depends_on = [module.lb_controller_pod_identity]
}

# ============================ Storage ============================
# EBS CSI driver itself is an EKS managed addon (cluster stack). Here we add a
# default gp3 StorageClass: encrypted, WaitForFirstConsumer so the volume is
# created in the same AZ as the pod that claims it.
resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
    fsType    = "ext4"
  }
}

# ============================ Metrics ============================
resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/metrics-server"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version

  atomic          = true
  cleanup_on_fail = true
  wait            = true

  values = [yamlencode({
    replicas            = 2
    podDisruptionBudget = { enabled = true, maxUnavailable = 1 }
    # Chart default requests 100m/200Mi per replica; measured ~3m / 21Mi.
    resources = {
      requests = { cpu = "50m", memory = "64Mi" }
      limits   = { memory = "256Mi" }
    }
  })]
}
