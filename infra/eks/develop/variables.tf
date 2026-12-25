variable "aws_region" {
  type    = string
  default = "ap-northeast-1"
}

variable "cluster_name" {
  type    = string
  default = "telephony-develop"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,37}[a-z0-9]$", var.cluster_name))
    error_message = "Use a lowercase name of 4 to 39 characters suitable for ECR and IAM."
  }
}

variable "display_name" {
  description = "Prefix for editable AWS display tags."
  type        = string
  default     = null
}

variable "vpc_name" {
  description = "Name tag for the development VPC."
  type        = string
  default     = null
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
}

variable "allocate_gateway_eip" {
  description = "Allocate an Elastic IP for the gateway. Otherwise use the public IPv4 address assigned at launch."
  type        = bool
  default     = true
}

variable "availability_zones" {
  type    = list(string)
  default = ["ap-northeast-1a", "ap-northeast-1c"]

  validation {
    condition     = length(var.availability_zones) == 2 && length(distinct(var.availability_zones)) == 2
    error_message = "Set two different Availability Zones. The first hosts the worker and gateway."
  }
}

variable "api_access_cidrs" {
  description = "IPv4 CIDRs for the operator and the existing Jenkins host's public egress."
  type        = set(string)

  validation {
    condition     = length(var.api_access_cidrs) > 0 && alltrue([for cidr in var.api_access_cidrs : can(cidrnetmask(cidr)) && !endswith(cidr, "/0")])
    error_message = "Supply restricted IPv4 CIDRs for Jenkins and the operator."
  }
}

variable "sip_signalling_cidrs" {
  description = "Current carrier signalling IPv4 CIDRs."
  type        = set(string)

  validation {
    condition     = length(var.sip_signalling_cidrs) > 0 && alltrue([for cidr in var.sip_signalling_cidrs : can(cidrnetmask(cidr)) && !endswith(cidr, "/0")])
    error_message = "Supply restricted carrier signalling IPv4 CIDRs."
  }
}

variable "sip_media_cidrs" {
  description = "Current carrier media IPv4 CIDRs."
  type        = set(string)

  validation {
    condition     = length(var.sip_media_cidrs) > 0 && alltrue([for cidr in var.sip_media_cidrs : can(cidrnetmask(cidr)) && !endswith(cidr, "/0")])
    error_message = "Supply restricted carrier media IPv4 CIDRs."
  }
}

variable "jenkins_principal_arn" {
  description = "IAM user or role underlying the existing Jenkins AWS credential. Grant this principal sts:AssumeRole on the deployment role if needed."
  type        = string

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:(role|user)/[^[:space:]]+$", var.jenkins_principal_arn))
    error_message = "Supply the Jenkins IAM user or role ARN."
  }
}
