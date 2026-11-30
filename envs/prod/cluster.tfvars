# Prod: highly available across 3 AZs.
environment = "prod"
vpc_cidr    = "10.30.0.0/16"
az_count    = 3

single_nat_gateway      = false # NAT per AZ: an AZ outage doesn't cut egress for the others
flow_log_retention_days = 90

kubernetes_version         = "1.35"
cluster_log_retention_days = 90

# Restrict to corporate egress / VPN CIDRs in a real company, or go private-only
# with self-hosted runners inside the VPC.
endpoint_public_access_cidrs = ["0.0.0.0/0"]

node_groups = {
  general = {
    instance_types = ["m7i.large", "m6i.large"] # diversified for capacity
    min_size       = 3
    max_size       = 6
    desired_size   = 3
  }
}
