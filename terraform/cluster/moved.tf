# The first dev apply registered the plan role as "cluster_creator" (see eks.tf).
# Re-key that existing entry as "ci-plan" instead of destroy+create, which would
# collide (one access entry per principal per cluster).
moved {
  from = module.eks.aws_eks_access_entry.this["cluster_creator"]
  to   = module.eks.aws_eks_access_entry.this["ci-plan"]
}
