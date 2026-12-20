resource "aws_eks_cluster" "main" {
  name = "${var.environment}-${var.cluster_name}"

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }

  role_arn = aws_iam_role.cluster.arn
  version  = var.cluster_version

  vpc_config {
    subnet_ids = var.private_subnet_ids

    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.eks_public_access_cidrs
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster_AmazonEKSClusterPolicy,
  ]
}

# Permissions boundary created in bootstrap, required on every role below

data "aws_iam_policy" "workload_boundary" {
  name = "fulfill-eks-workload-boundary"
}

resource "aws_iam_role" "cluster" {
  name                 = "${var.environment}-${var.cluster_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Principal = {
          Service = "eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "cluster_AmazonEKSClusterPolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.cluster.name
}

# Creating the EKS managed node groups in 3 AZs

resource "aws_eks_node_group" "main" {

  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${var.environment}-${var.node_group_name}"
  node_role_arn   = aws_iam_role.node_group.arn
  subnet_ids      = var.private_subnet_ids

  scaling_config {
    desired_size = var.node_group_desired_size
    max_size     = var.node_group_max_size
    min_size     = var.node_group_min_size
  }

  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.AmazonEKSWorkerNodePolicy,
    aws_iam_role_policy_attachment.AmazonEKS_CNI_Policy,
    aws_iam_role_policy_attachment.AmazonEC2ContainerRegistryReadOnly,
    aws_eks_addon.vpc_cni,
  ]
}

resource "aws_iam_role" "node_group" {
  name                 = "${var.environment}-${var.node_group_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
    Version = "2012-10-17"
  })
}

resource "aws_iam_role_policy_attachment" "AmazonEKSWorkerNodePolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "AmazonEKS_CNI_Policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "AmazonEC2ContainerRegistryReadOnly" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.node_group.name
}

# Creating the EKS Pod Identity agent addon

resource "aws_eks_addon" "pod_identity_agent" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "eks-pod-identity-agent"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [
    aws_eks_node_group.main
  ]
}

# Granting user access to the EKS cluster

resource "aws_eks_access_entry" "admin_user_access" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = var.admin_user_arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admin_user_access_policy" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_eks_access_entry.admin_user_access.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# Granting the GitHub infra pipeline role access to the EKS cluster

data "aws_iam_role" "github_infra" {
  name = var.github_infra_role_name
}

resource "aws_eks_access_entry" "github_infra_access" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = data.aws_iam_role.github_infra.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "github_infra_access_policy" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_eks_access_entry.github_infra_access.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}

# EKS networking, DNS, Snapshot Controller, and EBS CSI driver addons

resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  resolve_conflicts_on_update = "PRESERVE"

  configuration_values = jsonencode({
    env = {
      ENABLE_PREFIX_DELEGATION = "true"
      WARM_PREFIX_TARGET       = "1"
    }
  })
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  resolve_conflicts_on_update = "PRESERVE"
}

resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [
    aws_eks_node_group.main
  ]
}

resource "aws_eks_addon" "metrics_server" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "metrics-server"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [
    aws_eks_node_group.main
  ]
}

resource "aws_eks_addon" "ebs_csi_driver" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "aws-ebs-csi-driver"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [
    aws_eks_node_group.main,
    aws_eks_addon.pod_identity_agent,
    aws_iam_role_policy_attachment.ebs_csi_pod_identity_policy_attachment,
    aws_eks_pod_identity_association.ebs_csi_pod_identity_association
  ]
}

resource "aws_eks_addon" "snapshot_controller" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "snapshot-controller"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [
    aws_eks_node_group.main
  ]
}

# Pod Identity Association for SQS

resource "aws_iam_role" "sqs_pod_identity" {
  name                 = "${var.environment}-${var.sqs_pod_identity_role_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Sid    = ""
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_policy" "sqs_pod_identity_policy" {
  name = "${var.environment}-${var.sqs_pod_identity_policy_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes"
        ]
        Resource = [
          var.worker_queue_arn,
          var.worker_dlq_arn
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "sqs_pod_identity_policy_attachment" {
  policy_arn = aws_iam_policy.sqs_pod_identity_policy.arn
  role       = aws_iam_role.sqs_pod_identity.name
}

resource "aws_eks_pod_identity_association" "sqs_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "apps"
  service_account = var.sqs_pod_identity_service_account
  role_arn        = aws_iam_role.sqs_pod_identity.arn
}

# Pod Identity Association for External Secrets Operator

resource "aws_iam_role" "eso_pod_identity" {
  name                 = "${var.environment}-${var.eso_pod_identity_role_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Sid    = ""
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_policy" "eso_pod_identity_policy" {
  name = "${var.environment}-${var.eso_pod_identity_policy_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [
          var.kubernetes_secret_arn,
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "eso_pod_identity_policy_attachment" {
  policy_arn = aws_iam_policy.eso_pod_identity_policy.arn
  role       = aws_iam_role.eso_pod_identity.name
}

resource "aws_eks_pod_identity_association" "eso_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "external-secrets"
  service_account = "external-secrets"
  role_arn        = aws_iam_role.eso_pod_identity.arn
}

# Pod Identity Association for the EBS CSI Driver

resource "aws_iam_role" "ebs_csi_pod_identity" {
  name                 = "${var.environment}-${var.ebs_csi_pod_identity_role_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Sid    = ""
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ebs_csi_pod_identity_policy_attachment" {
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
  role       = aws_iam_role.ebs_csi_pod_identity.name
}

resource "aws_eks_pod_identity_association" "ebs_csi_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "kube-system"
  service_account = "ebs-csi-controller-sa"
  role_arn        = aws_iam_role.ebs_csi_pod_identity.arn
}

# Pod Identity Association for ExternalDNS

data "aws_route53_zone" "hosted_zone" {
  name = var.hosted_zone_name
}

resource "aws_iam_role" "external_dns_pod_identity" {
  name                 = "${var.environment}-${var.external_dns_pod_identity_role_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Sid    = ""
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_policy" "external_dns_pod_identity_policy" {
  name = "${var.environment}-${var.external_dns_pod_identity_policy_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "route53:ChangeResourceRecordSets"
        ]
        Resource = [
          data.aws_route53_zone.hosted_zone.arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:ListResourceRecordSets",
          "route53:ListTagsForResources"
        ]
        Resource = [
          "*"
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "external_dns_pod_identity_policy_attachment" {
  policy_arn = aws_iam_policy.external_dns_pod_identity_policy.arn
  role       = aws_iam_role.external_dns_pod_identity.name
}

resource "aws_eks_pod_identity_association" "external_dns_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "external-dns"
  service_account = "external-dns"
  role_arn        = aws_iam_role.external_dns_pod_identity.arn
}

# Creating Pod Identity Association for StatefulSet S3 Backup

resource "aws_s3_bucket" "s3bucket" {
  bucket = "${var.environment}-${var.s3_postgresql_snapshot_bucket_name}"
}

resource "aws_kms_key" "s3bucket" {
  description             = "KMS key for encrypting the PostgreSQL snapshot S3 bucket"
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

resource "aws_s3_bucket_lifecycle_configuration" "s3bucket" {
  bucket = aws_s3_bucket.s3bucket.id

  rule {
    id     = "Delete PostgreSQL dumps older than 30 days"
    status = "Enabled"
    filter {
      prefix = "snapshots/"
    }
    expiration {
      days = 30
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  depends_on = [
    aws_s3_bucket_versioning.s3bucket
  ]
}

resource "aws_iam_role" "s3_postgresql_pod_identity" {
  name                 = "${var.environment}-${var.s3_postgresql_pod_identity_role_name}-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Sid    = ""
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_policy" "s3_postgresql_pod_identity_policy" {
  name = "${var.environment}-${var.s3_postgresql_pod_identity_policy_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = [
          aws_s3_bucket.s3bucket.arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "s3:PutObject",
          "s3:GetObject",
          "s3:DeleteObject",
          "s3:AbortMultipartUpload",
          "s3:ListMultipartUploadParts"
        ]
        Resource = [
          "${aws_s3_bucket.s3bucket.arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey"
        ]
        Resource = [
          aws_kms_key.s3bucket.arn
        ]
      }
    ]
  })
}


resource "aws_iam_role_policy_attachment" "s3_postgresql_pod_identity_policy_attachment" {
  policy_arn = aws_iam_policy.s3_postgresql_pod_identity_policy.arn
  role       = aws_iam_role.s3_postgresql_pod_identity.name
}

resource "aws_eks_pod_identity_association" "s3_postgresql_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "postgres"
  service_account = "postgres"
  role_arn        = aws_iam_role.s3_postgresql_pod_identity.arn
}
# Karpenter
# Karpenter nodes reuse the managed node group role, which already has an EKS access entry

resource "aws_iam_instance_profile" "karpenter_node" {
  name = "${var.environment}-karpenter-node-instance-profile"
  role = aws_iam_role.node_group.name
}

# Tagging the cluster security group so Karpenter can discover it (subnets are tagged in the VPC module)

resource "aws_ec2_tag" "karpenter_cluster_security_group" {
  resource_id = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  key         = "karpenter.sh/discovery"
  value       = aws_eks_cluster.main.name
}

# Pod Identity Association for the Karpenter controller

resource "aws_iam_role" "karpenter_controller" {
  name                 = "${var.environment}-karpenter-controller-role"
  permissions_boundary = data.aws_iam_policy.workload_boundary.arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Principal = {
          Service = "pods.eks.amazonaws.com"
        }
      },
    ]
  })
}

resource "aws_iam_policy" "karpenter_controller_policy" {
  name = "${var.environment}-karpenter-controller-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ec2:CreateFleet",
          "ec2:CreateLaunchTemplate",
          "ec2:CreateTags",
          "ec2:RunInstances",
          "ec2:Describe*"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "ec2:TerminateInstances",
          "ec2:DeleteLaunchTemplate"
        ]
        Resource = [
          "*"
        ]
        Condition = {
          StringLike = {
            "aws:ResourceTag/karpenter.sh/nodepool" = "*"
          }
        }
      },
      {
        Effect = "Allow"
        Action = [
          "iam:PassRole"
        ]
        Resource = [
          aws_iam_role.node_group.arn
        ]
        Condition = {
          StringEquals = {
            "iam:PassedToService" = "ec2.amazonaws.com"
          }
        }
      },
      {
        Effect = "Allow"
        Action = [
          "iam:GetInstanceProfile"
        ]
        Resource = [
          aws_iam_instance_profile.karpenter_node.arn,
          "arn:aws:iam::*:instance-profile/${aws_eks_cluster.main.name}_*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "iam:ListInstanceProfiles"
        ]
        Resource = [
          "*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "eks:DescribeCluster"
        ]
        Resource = [
          aws_eks_cluster.main.arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "ssm:GetParameter"
        ]
        Resource = [
          "arn:aws:ssm:*::parameter/aws/service/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "pricing:GetProducts"
        ]
        Resource = [
          "*"
        ]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "karpenter_controller_policy_attachment" {
  policy_arn = aws_iam_policy.karpenter_controller_policy.arn
  role       = aws_iam_role.karpenter_controller.name
}

resource "aws_eks_pod_identity_association" "karpenter_pod_identity_association" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "kube-system"
  service_account = "karpenter"
  role_arn        = aws_iam_role.karpenter_controller.arn
}
