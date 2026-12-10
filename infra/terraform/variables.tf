variable "aws_region" {
  description = "AWS region with at least two Availability Zones."
  type        = string
  default     = "eu-west-1"
}
variable "environment" {
  description = "Short environment identifier."
  type        = string
  default     = "dev"
  validation {
    condition     = can(regex("^[a-z0-9]{2,8}$", var.environment))
    error_message = "Use 2-8 lowercase letters or digits."
  }
}
variable "instance_type" {
  description = "x86_64 EC2 instance type supported by the selected region."
  type        = string
  default     = "t3.micro"
}
