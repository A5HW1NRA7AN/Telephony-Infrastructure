locals {
  vpc_cidr           = "10.42.0.0/16"
  worker_subnet_cidr = "10.42.1.0/24"
  gateway_ip         = "10.42.0.10"
  private_subnets = {
    worker       = { index = 0, cidr = local.worker_subnet_cidr }
    controlplane = { index = 1, cidr = "10.42.2.0/24" }
  }
  carrier_rules = merge(
    { for cidr in var.sip_signalling_cidrs : "sip-udp-${cidr}" => { cidr = cidr, protocol = "udp", from = 5060, to = 5060 } },
    { for cidr in var.sip_signalling_cidrs : "sip-tcp-${cidr}" => { cidr = cidr, protocol = "tcp", from = 5060, to = 5060 } },
    { for cidr in var.sip_media_cidrs : "rtp-${cidr}" => { cidr = cidr, protocol = "udp", from = 16384, to = 32768 } },
  )
}

resource "aws_vpc" "telephony" {
  cidr_block           = local.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = var.vpc_name == null ? {} : { Name = var.vpc_name }
}

resource "aws_internet_gateway" "telephony" {
  vpc_id = aws_vpc.telephony.id
}

resource "aws_subnet" "gateway" {
  vpc_id            = aws_vpc.telephony.id
  availability_zone = var.availability_zones[0]
  cidr_block        = "10.42.0.0/24"

  map_public_ip_on_launch = !var.allocate_gateway_eip
}

resource "aws_subnet" "private" {
  for_each = local.private_subnets

  vpc_id            = aws_vpc.telephony.id
  availability_zone = var.availability_zones[each.value.index]
  cidr_block        = each.value.cidr

  tags = { Name = "${local.display_name}-${each.key}" }
}

resource "aws_route_table" "gateway" {
  vpc_id = aws_vpc.telephony.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.telephony.id
  }
}

resource "aws_route_table_association" "gateway" {
  subnet_id      = aws_subnet.gateway.id
  route_table_id = aws_route_table.gateway.id
}

resource "aws_route_table" "worker" {
  vpc_id = aws_vpc.telephony.id
}

resource "aws_route" "worker_internet" {
  route_table_id         = aws_route_table.worker.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.gateway.primary_network_interface_id

  depends_on = [aws_eip.gateway, aws_route_table_association.gateway]
}

resource "aws_route_table_association" "worker" {
  subnet_id      = aws_subnet.private["worker"].id
  route_table_id = aws_route_table.worker.id
}

resource "aws_security_group" "gateway" {
  name        = "${var.cluster_name}-gateway"
  description = "Telephony SIP/RTP ingress and private worker NAT"
  vpc_id      = aws_vpc.telephony.id
}

resource "aws_security_group" "worker" {
  name        = "${var.cluster_name}-worker"
  description = "Carrier traffic and gateway SIP health checks for the worker"
  vpc_id      = aws_vpc.telephony.id
}

resource "aws_vpc_security_group_ingress_rule" "gateway_carrier" {
  for_each = local.carrier_rules

  security_group_id = aws_security_group.gateway.id
  cidr_ipv4         = each.value.cidr
  ip_protocol       = each.value.protocol
  from_port         = each.value.from
  to_port           = each.value.to
}

resource "aws_vpc_security_group_ingress_rule" "gateway_nat" {
  security_group_id = aws_security_group.gateway.id
  cidr_ipv4         = local.worker_subnet_cidr
  ip_protocol       = "-1"
}

resource "aws_vpc_security_group_egress_rule" "gateway" {
  security_group_id = aws_security_group.gateway.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# DNAT preserves the carrier source address. The worker sees the same allowlist
# as the gateway and sends replies back through its default route.
resource "aws_vpc_security_group_ingress_rule" "worker_carrier" {
  for_each = local.carrier_rules

  security_group_id = aws_security_group.worker.id
  cidr_ipv4         = each.value.cidr
  ip_protocol       = each.value.protocol
  from_port         = each.value.from
  to_port           = each.value.to
}

resource "aws_vpc_security_group_ingress_rule" "worker_sip_probe" {
  security_group_id            = aws_security_group.worker.id
  referenced_security_group_id = aws_security_group.gateway.id
  ip_protocol                  = "tcp"
  from_port                    = 5060
  to_port                      = 5060
}
