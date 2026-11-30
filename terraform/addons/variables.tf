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
