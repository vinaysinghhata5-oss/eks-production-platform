variable "project" {
  description = "Short project name, prefix for all resources."
  type        = string
  default     = "eksprod"
}

variable "environment" {
  description = "Environment name (dev, prod)."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging or prod."
  }
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

# ---------------- Network ----------------
variable "vpc_cidr" {
  description = "VPC CIDR block. Use non-overlapping ranges per environment so VPCs can be peered later."
  type        = string
}

variable "az_count" {
  description = "Number of AZs (2 minimum for EKS, 3 recommended for prod)."
  type        = number
  default     = 3

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "single_nat_gateway" {
  description = "One shared NAT gateway (cheap, single-AZ failure domain) vs one per AZ (HA)."
  type        = bool
  default     = false
}

variable "flow_log_retention_days" {
  description = "Retention of VPC flow logs in CloudWatch."
  type        = number
  default     = 30
}

# ---------------- EKS ----------------
variable "kubernetes_version" {
  description = "EKS Kubernetes version. Upgrade one minor version at a time."
  type        = string
  default     = "1.35"
}

variable "endpoint_public_access" {
  description = "Expose the Kubernetes API publicly (still IAM-authenticated). Needed for GitHub-hosted runners; disable when using self-hosted runners inside the VPC."
  type        = bool
  default     = true
}

variable "endpoint_public_access_cidrs" {
  description = "CIDRs allowed to reach the public API endpoint."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "cluster_log_retention_days" {
  description = "Retention of control-plane logs."
  type        = number
  default     = 30
}

variable "node_groups" {
  description = "Managed node groups."
  type = map(object({
    instance_types = list(string)
    capacity_type  = optional(string, "ON_DEMAND")
    min_size       = number
    max_size       = number
    desired_size   = number
    disk_size_gb   = optional(number, 30)
    labels         = optional(map(string), {})
  }))
}

variable "cluster_admin_arns" {
  description = "Extra IAM principals (e.g. your SSO/admin role) granted cluster-admin through EKS access entries."
  type        = list(string)
  default     = []
}

variable "plan_role_arn" {
  description = "CI plan role. Gets read-only (AdminView) access so PR plans can diff in-cluster resources."
  type        = string
  default     = null
}
