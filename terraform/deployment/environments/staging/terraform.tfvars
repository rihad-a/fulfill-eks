# General Variables

aws_tags = {
  Project   = "eks-fulfill"
  Owner     = "rihad"
  Terraform = "true"
}

environment = "staging"

# VPC Variables

vpc_cidr = "10.3.0.0/16"

public_subnet_cidrs = {
  "eu-west-2a" = "10.3.1.0/24"
  "eu-west-2b" = "10.3.2.0/24"
  "eu-west-2c" = "10.3.3.0/24"
}

private_subnet_cidrs = {
  "eu-west-2a" = "10.3.101.0/24"
  "eu-west-2b" = "10.3.102.0/24"
  "eu-west-2c" = "10.3.103.0/24"
}

interface_endpoints = {
  "ecr_api"        = "ecr.api"
  "ecr_dkr"        = "ecr.dkr"
  "sts"            = "sts"
  "secretsmanager" = "secretsmanager"
  "sqs"            = "sqs"
  "ec2"            = "ec2"
  "eks_auth"       = "eks-auth"
  "ssm"            = "ssm"
}

# EKS Variables

cluster_name = "fulfill-eks-cluster"

cluster_version = "1.35"

github_infra_role_name = "fulfill-eks-github-infra-role"

node_group_name = "fulfill-eks-node-group"

node_group_desired_size = 3

node_group_max_size = 3

node_group_min_size = 3

sqs_pod_identity_role_name = "sqs-pod-identity"

sqs_pod_identity_policy_name = "sqs-pod-identity-policy"

sqs_pod_identity_service_account = "sqs-sa"

eso_pod_identity_role_name = "eso-pod-identity"

eso_pod_identity_policy_name = "eso-pod-identity-policy"

ebs_csi_pod_identity_role_name = "ebs-csi-pod-identity"

external_dns_pod_identity_role_name = "external-dns-pod-identity"

external_dns_pod_identity_policy_name = "external-dns-pod-identity-policy"

hosted_zone_name = "networking.rihad.co.uk"

s3_postgresql_snapshot_bucket_name = "fulfill-eks-postgres-snapshots"

s3_postgresql_pod_identity_role_name = "s3-postgresql-pod-identity"

s3_postgresql_pod_identity_policy_name = "s3-postgresql-pod-identity-policy"

# SQS Variables

worker_queue_name = "worker-events-queue"

worker_dlq_name = "worker-dlq"

visibility_timeout_seconds = 30

max_receive_count = 3

# Secrets Manager Variables

postgres_user = "fulfill"
postgres_db   = "fulfill_eks"
recovery_window_in_days = 0