# Dev: cost-optimised, disposable. Destroy when not practising.
environment = "dev"
vpc_cidr    = "10.20.0.0/16"
az_count    = 2

single_nat_gateway      = true # ~$32/month saved vs one per AZ; accepted single-AZ egress risk
flow_log_retention_days = 7

kubernetes_version         = "1.35"
cluster_log_retention_days = 7

node_groups = {
  general = {
    instance_types = ["m7i-flex.large"] # 2 vCPU / 8 GiB, free-tier eligible
    min_size       = 2
    max_size       = 3
    desired_size   = 2
  }
}
