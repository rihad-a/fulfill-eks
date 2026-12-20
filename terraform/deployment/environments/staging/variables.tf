# General Variables

variable "aws_tags" {
  description = "Tags for Resources"
  type        = map(string)
}

variable "environment" {
  description = "The environment name (e.g., dev, staging, prod)"
  type        = string
}

# VPC Variables

variable "vpc_cidr" {
  description = "The CIDR block for the VPC"
  type        = string
}

variable "public_subnet_cidrs" {
  type        = map(string)
  description = "The CIDR block for the public subnets"
}

variable "private_subnet_cidrs" {
  type        = map(string)
  description = "The CIDR block for the private subnets"
}

variable "interface_endpoints" {
  type        = map(string)
  description = "The values for the different interface endpoints to be created"
}

# EKS Variables

variable "cluster_name" {
  description = "The name of the EKS cluster"
  type        = string
}

variable "cluster_version" {
  description = "The Kubernetes version for the EKS cluster"
  type        = string
}

variable "node_group_name" {
  description = "The name of the EKS node group"
  type        = string
}

variable "node_group_desired_size" {
  description = "Desired number of worker nodes"
  type        = number
}

variable "node_group_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
}

variable "node_group_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
}

variable "admin_user_arn" {
  description = "The ARN to grant the admin user CLI access to the EKS cluster"
  type        = string
  sensitive   = true
}

variable "github_infra_role_name" {
  description = "The name of the GitHub infra pipeline role to grant access to the EKS cluster"
  type        = string
}

variable "eks_public_access_cidrs" {
  description = "List of CIDR blocks that can access the Amazon EKS public API server endpoint"
  type        = list(string)
  sensitive   = true
}

variable "sqs_pod_identity_role_name" {
  description = "The name of the IAM role for the SQS pod identity association"
  type        = string
}

variable "sqs_pod_identity_policy_name" {
  description = "The name of the IAM policy for the SQS pod identity association"
  type        = string
}

variable "sqs_pod_identity_service_account" {
  description = "The service account for the SQS pod identity association"
  type        = string
}

variable "eso_pod_identity_role_name" {
  description = "The name of the IAM role for the External Secrets Operator pod identity association"
  type        = string
}

variable "eso_pod_identity_policy_name" {
  description = "The name of the IAM policy for the External Secrets Operator pod identity association"
  type        = string
}

variable "ebs_csi_pod_identity_role_name" {
  description = "The name of the IAM role for the EBS CSI driver pod identity association"
  type        = string
}

variable "external_dns_pod_identity_role_name" {
  description = "The name of the IAM role for the ExternalDNS pod identity association"
  type        = string
}

variable "external_dns_pod_identity_policy_name" {
  description = "The name of the IAM policy for the ExternalDNS pod identity association"
  type        = string
}

variable "hosted_zone_name" {
  description = "The name of the Route 53 hosted zone managed by ExternalDNS"
  type        = string
}

variable "s3_postgresql_snapshot_bucket_name" {
  description = "The name of the S3 bucket for PostgreSQL snapshots"
  type        = string
}

variable "s3_postgresql_pod_identity_role_name" {
  description = "The name of the IAM role for the S3 PostgreSQL pod identity association"
  type        = string
}

variable "s3_postgresql_pod_identity_policy_name" {
  description = "The name of the IAM policy for the S3 PostgreSQL pod identity association"
  type        = string
}

# SQS Variables

variable "worker_queue_name" {
  description = "Base name for the worker event bus"
  type        = string
}

variable "worker_dlq_name" {
  description = "Base name for the worker dead letter queue"
  type        = string
}

variable "visibility_timeout_seconds" {
  description = "How long a message is hidden from other workers while being processed"
  type        = number
}

variable "max_receive_count" {
  description = "Number of times a message can fail before moving to the DLQ"
  type        = number
}

# Secrets Manager Variables

variable "postgres_user" {
  description = "The name of the PostgreSQL user"
  type        = string
}

variable "postgres_db" {
  description = "The name of the PostgreSQL database"
  type        = string
}

variable "recovery_window_in_days" {
  description = "The number of days before the secret is deleted"
  type        = number
}