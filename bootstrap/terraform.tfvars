project     = "eksprod"
region      = "us-east-1"
github_org  = "vinaysinghhata5-oss"
github_repo = "eks-production-platform"

# Repo uses immutable OIDC subjects (gh api repos/OWNER/REPO/actions/oidc/customization/sub)
github_owner_id = "234816913"
github_repo_id  = "1477683643"

# Account already has token.actions.githubusercontent.com (from terraform-aws-platform)
create_github_oidc_provider = false
