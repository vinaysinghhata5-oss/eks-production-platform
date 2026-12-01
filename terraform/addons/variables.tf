variable "project" {
  description = "Short project name; must match the cluster stack."
  type        = string
  default     = "eksprod"
}

variable "environment" {
  description = "Environment name; must match the cluster stack."
  type        = string
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "lb_controller_chart_version" {
  description = "aws-load-balancer-controller Helm chart version (pinned; bump through a PR)."
  type        = string
  default     = "3.7.0"
}

variable "lb_controller_replicas" {
  description = "Controller replicas (leader election; 2 for HA)."
  type        = number
  default     = 2
}

variable "metrics_server_chart_version" {
  description = "metrics-server Helm chart version (needed by HorizontalPodAutoscaler)."
  type        = string
  default     = "3.14.0"
}

variable "argocd_chart_version" {
  description = "argo-cd Helm chart version (10.20.1 = Argo CD v3.6.3)."
  type        = string
  default     = "10.20.1"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm chart version (bootstraps the root app-of-apps)."
  type        = string
  default     = "2.0.9"
}

variable "gitops_repo_url" {
  description = "Git repository Argo CD's root application tracks."
  type        = string
  default     = "https://github.com/vinaysinghhata5-oss/ecommerce-gitops.git"
}

variable "kube_prometheus_stack_chart_version" {
  description = "kube-prometheus-stack Helm chart version."
  type        = string
  default     = "94.2.2"
}

variable "prometheus_retention" {
  description = "How long Prometheus keeps metrics."
  type        = string
  default     = "7d"
}

variable "prometheus_storage_size" {
  description = "Prometheus EBS volume size."
  type        = string
  default     = "10Gi"
}

variable "slack_webhook_url" {
  description = "Slack incoming-webhook URL for Alertmanager (#infra). Comes from the GitHub secret SLACK_WEBHOOK_URL via TF_VAR_; empty = alerts are not sent anywhere."
  type        = string
  default     = ""
  sensitive   = true
}

variable "claude_code_oauth_token" {
  description = "Claude credential for the cloudops agent (from `claude setup-token`); GitHub secret CLAUDE_CODE_OAUTH_TOKEN."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudops_slack_bot_token" {
  description = "cloudops Slack app bot token (xoxb-…); GitHub secret CLOUDOPS_SLACK_BOT_TOKEN."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudops_slack_app_token" {
  description = "cloudops Slack app-level token for Socket Mode (xapp-…); GitHub secret CLOUDOPS_SLACK_APP_TOKEN."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudops_alerts_enabled" {
  description = "Send critical/warning alerts to the cloudops agent for automatic read-only investigation."
  type        = bool
  default     = true
}

# ------------------------------- Karpenter -----------------------------------
variable "karpenter_chart_version" {
  description = "Karpenter and karpenter-crd chart version (kept identical)."
  type        = string
  default     = "1.15.3"
}

variable "karpenter_replicas" {
  description = "Karpenter controller replicas (leader election; 2 for HA)."
  type        = number
  default     = 2
}

variable "karpenter_ami_alias" {
  description = "Pinned EKS AL2023 AMI release for Karpenter nodes (al2023@vYYYYMMDD). Bump via PR."
  type        = string
  default     = "al2023@v20261119"
}

variable "karpenter_instance_types" {
  description = "Instance types Karpenter may launch."
  type        = list(string)
  default     = ["m7i-flex.large", "c7i-flex.large"]
}

variable "karpenter_capacity_types" {
  description = "on-demand and/or spot."
  type        = list(string)
  default     = ["on-demand"]
}

variable "karpenter_cpu_limit" {
  description = "Max total vCPU of Karpenter-launched nodes (cost ceiling)."
  type        = number
  default     = 4
}

variable "karpenter_node_disk_gb" {
  description = "Root volume size for Karpenter nodes."
  type        = number
  default     = 20
}
