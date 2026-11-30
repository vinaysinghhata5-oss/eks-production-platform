# Shared backend settings. CI adds: bucket (vars.TF_STATE_BUCKET) and
# key = "prod/<stack>.tfstate". S3 native locking replaces DynamoDB (TF >= 1.10).
region       = "us-east-1"
encrypt      = true
use_lockfile = true
