module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = local.name
  kubernetes_version = var.kubernetes_version

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.intra_subnets

  endpoint_private_access      = true
  endpoint_public_access       = var.endpoint_public_access
  endpoint_public_access_cidrs = var.endpoint_public_access_cidrs

  # Envelope-encrypt Kubernetes Secrets with a customer-managed KMS key.
  create_kms_key = true
  encryption_config = {
    resources = ["secrets"]
  }

  enabled_log_types                      = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  cloudwatch_log_group_retention_in_days = var.cluster_log_retention_days

  # Access entries (API mode) replace the legacy aws-auth ConfigMap.
  # Creator-based admin is OFF on purpose: the module resolves "creator" from the
  # caller at PLAN time, and our saved plans are made by the read-only plan role.
  # Cluster admin goes to the environment's apply role, by name.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries                           = local.access_entries

  # Same reason: don't let "whoever ran plan" become the KMS key administrator.
  kms_key_administrators = [local.deployer_role_arn]

  # Prod clusters cannot be deleted by accident.
  deletion_protection = var.environment == "prod"

  addons = {
    # Networking addons must exist before nodes join, or nodes stay NotReady.
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        enableNetworkPolicy = "true" # enforce Kubernetes NetworkPolicy in the VPC CNI
        env = {
          ENABLE_PREFIX_DELEGATION = "true" # ~110 pods per node instead of ~29
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    coredns    = {}

    # EBS CSI driver: credentials via EKS Pod Identity (no OIDC trust policy to maintain).
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = module.ebs_csi_pod_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  eks_managed_node_groups = {
    for name, ng in var.node_groups : name => {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = ng.instance_types
      capacity_type  = ng.capacity_type
      min_size       = ng.min_size
      max_size       = ng.max_size
      desired_size   = ng.desired_size
      labels         = merge({ "node-group" = name }, ng.labels)

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = ng.disk_size_gb
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      # IMDSv2 only; hop limit 1 stops pods from stealing the node role.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }

      update_config = {
        max_unavailable_percentage = 33
      }

      node_repair_config = {
        enabled = true
      }
    }
  }

  node_security_group_tags = {
    # Lets Karpenter / LBC discover the node SG if added later.
    "karpenter.sh/discovery" = local.name
  }
}

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  # Created by bootstrap/: <project>-gha-apply-<env>. Runs every apply (CI).
  deployer_role_arn = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-gha-apply-${var.environment}"

  access_entries = merge(
    {
      deployer = {
        principal_arn = local.deployer_role_arn
        policy_associations = {
          admin = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
    {
      for i, arn in var.cluster_admin_arns : "admin-${i}" => {
        principal_arn = arn
        policy_associations = {
          admin = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
    var.plan_role_arn == null ? {} : {
      ci-plan = {
        principal_arn = var.plan_role_arn
        policy_associations = {
          view = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminViewPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    }
  )
}

module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.11.0"

  name                      = "${local.name}-ebs-csi"
  attach_aws_ebs_csi_policy = true
}
