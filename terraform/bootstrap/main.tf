# S3 Bucket Creation

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "s3bucket" {
  bucket = "eks-fulfill-${data.aws_caller_identity.current.account_id}"
}

 resource "aws_kms_key" "s3bucket" {
   description             = "KMS key for encrypting the above S3 bucket"
   deletion_window_in_days = 7
   enable_key_rotation     = true
 }

 resource "aws_s3_bucket_server_side_encryption_configuration" "s3bucket" {
  bucket = aws_s3_bucket.s3bucket.id
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.s3bucket.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

 data "aws_iam_policy_document" "s3bucket_deny_insecure_transport" {
   statement {
     sid    = "DenyInsecureTransport"
     effect = "Deny"
     principals {
       type        = "*"
       identifiers = ["*"]
     }
     actions = ["s3:*"]
     resources = [
       aws_s3_bucket.s3bucket.arn,
       "${aws_s3_bucket.s3bucket.arn}/*"
     ]
     condition {
       test     = "Bool"
       variable = "aws:SecureTransport"
       values   = ["false"]
     }
   }
 }
 resource "aws_s3_bucket_policy" "s3bucket" {
   bucket = aws_s3_bucket.s3bucket.id
   policy = data.aws_iam_policy_document.s3bucket_deny_insecure_transport.json
 }

resource "aws_s3_bucket_versioning" "s3bucket" {
  bucket = aws_s3_bucket.s3bucket.id
  versioning_configuration {
    status = "Enabled"
  }
}
resource "aws_s3_bucket_public_access_block" "s3bucket" {
  bucket = aws_s3_bucket.s3bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}


# Hosted Zone Creation

resource "aws_route53_zone" "networking" {
  name = var.hosted_zone_name
}

output "ns" {
  value = aws_route53_zone.networking.name_servers
}

# Linkage Of Route53 Hosted Zone NS' to Cloudflare


data "cloudflare_zone" "domain_zone" {
  zone_id = var.domain_zone_id
}

resource "cloudflare_dns_record" "route53-ns" {
  name    = "networking"
  count   = length(aws_route53_zone.networking.name_servers)
  ttl     = 300
  type    = "NS"
  content = element(aws_route53_zone.networking.name_servers, count.index)
  zone_id = data.cloudflare_zone.domain_zone.zone_id
}

# GitHub Actions OIDC Roles

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

# Role for the build, push and promote pipeline

resource "aws_iam_role" "github_app" {
  name = var.github_app_role_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          }
          StringLike = {
            "token.actions.githubusercontent.com:sub" = var.github_oidc_subject
          }
        }
      },
    ]
  })
}

resource "aws_iam_policy" "github_app_policy" {
  name = "${var.github_app_role_name}-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:CreateRepository",
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage"
        ]
        Resource = [
          "arn:aws:ecr:eu-west-2:${data.aws_caller_identity.current.account_id}:repository/fulfill-eks/*"
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_app_policy_attachment" {
  policy_arn = aws_iam_policy.github_app_policy.arn
  role       = aws_iam_role.github_app.name
}

# Permissions boundary required on every role the infra pipeline creates

resource "aws_iam_policy" "workload_boundary" {
  name = "fulfill-eks-workload-boundary"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        NotAction = [
          "iam:*",
          "sts:AssumeRole",
          "organizations:*",
          "account:*"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:CreateServiceLinkedRole",
          "iam:Get*",
          "iam:List*"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:PassRole"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/prod-*"
        ]
        Condition = {
          StringEquals = {
            "iam:PassedToService" = "ec2.amazonaws.com"
          }
        }
      },
    ]
  })
}

# Role for the Terraform and Kubernetes pipelines

resource "aws_iam_role" "github_infra" {
  name = var.github_infra_role_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
            "token.actions.githubusercontent.com:sub" = var.github_infra_oidc_subjects
          }
        }
      },
    ]
  })
}

resource "aws_iam_policy" "github_infra_services_policy" {
  name = "${var.github_infra_role_name}-services-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ec2:*",
          "eks:*",
          "kms:*",
          "s3:*",
          "sqs:*",
          "secretsmanager:*",
          "route53:Get*",
          "route53:List*"
        ]
        Resource = [
          "*"
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_infra_services_policy_attachment" {
  policy_arn = aws_iam_policy.github_infra_services_policy.arn
  role       = aws_iam_role.github_infra.name
}

resource "aws_iam_policy" "github_infra_iam_policy" {
  name = "${var.github_infra_role_name}-iam-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "iam:GetRole",
          "iam:GetRolePolicy",
          "iam:ListRoleTags",
          "iam:ListRolePolicies",
          "iam:ListAttachedRolePolicies",
          "iam:ListInstanceProfilesForRole",
          "iam:GetInstanceProfile",
          "iam:GetPolicy",
          "iam:ListPolicies",
          "iam:GetPolicyVersion",
          "iam:ListPolicyVersions",
          "iam:ListPolicyTags"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:DeleteRole",
          "iam:UpdateAssumeRolePolicy",
          "iam:TagRole",
          "iam:UntagRole",
          "iam:DetachRolePolicy",
          "iam:PassRole"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/prod-*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:CreateRole"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/prod-*"
        ]
        Condition = {
          StringEquals = {
            "iam:PermissionsBoundary" = aws_iam_policy.workload_boundary.arn
          }
        }
      },
      {
        Effect = "Allow"
        Action = [
          "iam:AttachRolePolicy"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/prod-*"
        ]
        Condition = {
          StringEquals = {
            "iam:PermissionsBoundary" = aws_iam_policy.workload_boundary.arn
          }
          ArnLike = {
            "iam:PolicyARN" = [
              "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/dev-*",
              "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/staging-*",
              "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/prod-*",
              "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
              "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy",
              "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
              "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
              "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
            ]
          }
        }
      },
      {
        Effect = "Allow"
        Action = [
          "iam:CreatePolicy",
          "iam:DeletePolicy",
          "iam:CreatePolicyVersion",
          "iam:DeletePolicyVersion",
          "iam:TagPolicy",
          "iam:UntagPolicy"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/prod-*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:CreateInstanceProfile",
          "iam:DeleteInstanceProfile",
          "iam:AddRoleToInstanceProfile",
          "iam:RemoveRoleFromInstanceProfile",
          "iam:TagInstanceProfile",
          "iam:UntagInstanceProfile"
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:instance-profile/dev-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:instance-profile/staging-*",
          "arn:aws:iam::${data.aws_caller_identity.current.account_id}:instance-profile/prod-*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:CreateServiceLinkedRole"
        ]
        Resource = [
          "*"
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_infra_iam_policy_attachment" {
  policy_arn = aws_iam_policy.github_infra_iam_policy.arn
  role       = aws_iam_role.github_infra.name
}