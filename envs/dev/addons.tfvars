environment            = "dev"
lb_controller_replicas = 2

# Karpenter: free-plan-eligible x86 types only, on-demand, at most 2 extra nodes.
karpenter_replicas       = 1
karpenter_instance_types = ["m7i-flex.large", "c7i-flex.large"]
karpenter_capacity_types = ["on-demand"]
karpenter_cpu_limit      = 4
