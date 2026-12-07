terraform {
  required_version = ">= 1.6, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.26, < 7.0"
    }
  }

  backend "local" {}
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = { Project = var.cluster_name, Environment = "development" }
  }
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

resource "aws_eks_cluster" "telephony" {
  name     = var.cluster_name
  role_arn = aws_iam_role.cluster.arn
  version  = var.kubernetes_version

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }

  upgrade_policy {
    support_type = "STANDARD"
  }

  vpc_config {
    subnet_ids              = [for subnet in aws_subnet.private : subnet.id]
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.api_access_cidrs
  }

  depends_on = [aws_iam_role_policy_attachment.cluster]
}

resource "aws_launch_template" "worker" {
  name = "${var.cluster_name}-worker"
  vpc_security_group_ids = [
    aws_security_group.worker.id,
    aws_eks_cluster.telephony.vpc_config[0].cluster_security_group_id,
  ]

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 40
      encrypted             = true
      delete_on_termination = true
    }
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.cluster_name}-worker", TelephonyWorker = var.cluster_name }
  }
}

resource "aws_eks_node_group" "worker" {
  cluster_name    = aws_eks_cluster.telephony.name
  node_group_name = "${var.cluster_name}-worker"
  node_role_arn   = aws_iam_role.worker.arn
  subnet_ids      = [aws_subnet.private["worker"].id]
  instance_types  = ["t3.xlarge"]
  ami_type        = "AL2023_x86_64_STANDARD"
  capacity_type   = "ON_DEMAND"
  version         = aws_eks_cluster.telephony.version

  launch_template {
    id      = aws_launch_template.worker.id
    version = tostring(aws_launch_template.worker.latest_version)
  }

  scaling_config {
    min_size     = 1
    desired_size = 1
    max_size     = 1
  }

  update_config {
    max_unavailable = 1
    update_strategy = "MINIMAL"
  }

  depends_on = [aws_iam_role_policy_attachment.worker, aws_route.worker_internet, aws_route_table_association.worker]
}

resource "aws_eks_addon" "pod_identity" {
  cluster_name = aws_eks_cluster.telephony.name
  addon_name   = "eks-pod-identity-agent"

  depends_on = [aws_eks_node_group.worker]
}

resource "aws_eks_addon" "ebs" {
  cluster_name = aws_eks_cluster.telephony.name
  addon_name   = "aws-ebs-csi-driver"

  pod_identity_association {
    role_arn        = aws_iam_role.ebs.arn
    service_account = "ebs-csi-controller-sa"
  }

  depends_on = [aws_eks_addon.pod_identity, aws_iam_role_policy_attachment.ebs]
}

resource "aws_ecr_repository" "application" {
  for_each = toset(["lead-service", "event-publisher", "freeswitch"])

  name                 = "${var.cluster_name}-${each.key}"
  image_tag_mutability = "IMMUTABLE"
}

resource "aws_eks_access_entry" "jenkins" {
  cluster_name      = aws_eks_cluster.telephony.name
  principal_arn     = aws_iam_role.jenkins.arn
  kubernetes_groups = ["telephony-deployers"]
}

output "jenkins_environment" {
  description = "Copy these non-secret values to the existing Jenkins configuration."
  value = {
    TELEPHONY_EKS_REGION     = var.aws_region
    TELEPHONY_EKS_ACCOUNT_ID = data.aws_caller_identity.current.account_id
    TELEPHONY_EKS_CLUSTER    = aws_eks_cluster.telephony.name
    TELEPHONY_EKS_ROLE_ARN   = aws_iam_role.jenkins.arn
    TELEPHONY_EKS_PUBLIC_IP  = aws_eip.gateway.public_ip
  }
}

output "gateway_instance_id" {
  value = aws_instance.gateway.id
}
