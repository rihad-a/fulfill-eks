# General Variables

variable "aws_tags" {
  description = "Tags for Resources"
  type        = map(string)
}

# Bootstrap Variables

variable "hosted_zone_name" {
  type        = string
  description = "The name of the hosted zone to create"
}

variable "domain_zone_id" {
  type        = string
  description = "The ID of the Cloudflare zone to link to"
}

# GitHub Actions OIDC Variables

variable "github_oidc_subject" {
  type        = string
  description = "The GitHub OIDC subject allowed to assume the pipeline roles"
}

variable "github_app_role_name" {
  type        = string
  description = "The name of the IAM role for the build, push and promote pipeline"
}

variable "github_infra_role_name" {
  type        = string
  description = "The name of the IAM role for the Terraform and Kubernetes pipelines"
}
