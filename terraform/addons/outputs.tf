output "lb_controller_role_arn" {
  description = "IAM role used by the AWS Load Balancer Controller (via Pod Identity)."
  value       = module.lb_controller_pod_identity.iam_role_arn
}

output "default_storage_class" {
  description = "Default StorageClass for PersistentVolumeClaims."
  value       = kubernetes_storage_class_v1.gp3.metadata[0].name
}
