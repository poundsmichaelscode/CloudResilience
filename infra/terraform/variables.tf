variable "aws_region" { type = string  default = "eu-west-1" }
variable "project" { type = string  default = "cloudresilience" }
variable "environment" { type = string  default = "lab" }
variable "instance_type" { type = string  default = "t3.micro" }
variable "desired_capacity" { type = number  default = 2 }
variable "max_capacity" { type = number  default = 4 }
variable "min_capacity" { type = number  default = 2 }
variable "enable_nat_gateways" {
  type = bool
  default = true
  description = "Required for private EC2 bootstrapping in this lab. Two NAT gateways cost money."
}
