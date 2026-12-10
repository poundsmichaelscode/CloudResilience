variable "region" {
  description = "AWS Region with at least two available AZs."
  type = string
  default = "eu-west-1"
}
variable "project" {
  type = string
  default = "cloudresilience"
}
variable "environment" {
  type = string
  default = "lab"
}
variable "instance_type" {
  type = string
  default = "t3.micro"
}
