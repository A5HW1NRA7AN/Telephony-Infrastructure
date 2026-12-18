data "aws_ssm_parameter" "gateway_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "gateway" {
  ami                         = data.aws_ssm_parameter.gateway_ami.value
  instance_type               = "t3.small"
  subnet_id                   = aws_subnet.gateway.id
  private_ip                  = local.gateway_ip
  source_dest_check           = false
  vpc_security_group_ids      = [aws_security_group.gateway.id]
  iam_instance_profile        = aws_iam_instance_profile.gateway.name
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/gateway.sh.tftpl", {
    region             = var.aws_region
    cluster            = var.cluster_name
    vpc_id             = aws_vpc.telephony.id
    vpc_cidr           = local.vpc_cidr
    worker_subnet_id   = aws_subnet.private["worker"].id
    worker_subnet_cidr = local.worker_subnet_cidr
    gateway_ip         = local.gateway_ip
    signalling_cidrs   = join(", ", sort(tolist(var.sip_signalling_cidrs)))
    media_cidrs        = join(", ", sort(tolist(var.sip_media_cidrs)))
  })

  tags = { Name = "${local.display_name}-gateway" }

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "aws_eip" "gateway" {
  count = var.allocate_gateway_eip ? 1 : 0

  domain   = "vpc"
  instance = aws_instance.gateway.id

  depends_on = [aws_internet_gateway.telephony]
}

moved {
  from = aws_eip.gateway
  to   = aws_eip.gateway[0]
}
