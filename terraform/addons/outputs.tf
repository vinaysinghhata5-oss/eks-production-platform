output "lb_controller_role_arn" {
  description = "IAM role used by the AWS Load Balancer Controller (via Pod Identity)."
  value       = module.lb_controller_pod_identity.iam_role_arn
}

output "default_storage_class" {
  description = "Default StorageClass for PersistentVolumeClaims."
  value       = kubernetes_storage_class_v1.gp3.metadata[0].name
}

output "argocd_webhook_url" {
  description = "Payload URL for the GitHub webhook on the GitOps repo (content type application/json, push events)."
  value       = try("http://${kubernetes_ingress_v1.argocd_webhook.status[0].load_balancer[0].ingress[0].hostname}/api/webhook", "pending")
}

output "argocd_webhook_secret" {
  description = "Secret for the GitHub webhook. Read with: terraform output -raw argocd_webhook_secret"
  value       = random_password.argocd_webhook.result
  sensitive   = true
}

output "grafana_admin_password" {
  description = "Grafana admin password (user: admin). Read with: terraform output -raw grafana_admin_password"
  value       = random_password.grafana_admin.result
  sensitive   = true
}
