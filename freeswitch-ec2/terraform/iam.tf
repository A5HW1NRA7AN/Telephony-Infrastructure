# ── ECR read access for the private FreeSWITCH host ──────────────────────────
#
# aws_instance.freeswitch attaches the instance profile named by
# local.ecr_instance_profile_name so its Docker daemon can pull private ECR
# images without static credentials.
#
# This role was originally created out-of-band, so it is NOT managed here by
# default -- creating it would fail with EntityAlreadyExists against the live
# stacks. For a from-scratch apply in a fresh account, set:
#
#     create_ecr_read_role = true
#
# To bring an existing role under management instead:
#
#     terraform import 'aws_iam_role.ecr_read[0]'             EC2-ECR-Read-Role
#     terraform import 'aws_iam_instance_profile.ecr_read[0]' EC2-ECR-Read-Role

resource "aws_iam_role" "ecr_read" {
  count = var.create_ecr_read_role ? 1 : 0
  name  = var.ecr_read_role_name

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })

  tags = {
    Project = "FreeSWITCH-Telephony"
  }
}

resource "aws_iam_role_policy_attachment" "ecr_read_only" {
  count      = var.create_ecr_read_role ? 1 : 0
  role       = aws_iam_role.ecr_read[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_instance_profile" "ecr_read" {
  count = var.create_ecr_read_role ? 1 : 0
  name  = var.ecr_read_role_name
  role  = aws_iam_role.ecr_read[0].name
}

locals {
  ecr_instance_profile_name = var.create_ecr_read_role ? aws_iam_instance_profile.ecr_read[0].name : var.ecr_read_role_name
}
