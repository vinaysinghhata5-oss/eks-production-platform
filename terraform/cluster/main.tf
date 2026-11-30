data "aws_availability_zones" "available" {
  #checkov:skip=CKV_AWS_394:We take the first N of a name-sorted list; existing subnets are pinned in state, so a new AZ never moves them
  state = "available"

  # Only standard AZs (exclude Local Zones / Wavelength).
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  name = "${var.project}-${var.environment}"
  azs  = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    Stack       = "cluster"
  }
}
