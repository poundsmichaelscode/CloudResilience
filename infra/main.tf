terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.0" }
  }
}
provider "aws" { region = var.region }
data "aws_availability_zones" "available" { state = "available" }
data "aws_caller_identity" "current" {}
locals {
  name = "${var.project}-${var.environment}"
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
  tags = { Project = var.project, Environment = var.environment, ManagedBy = "Terraform" }
}
resource "aws_vpc" "main" {
  cidr_block = "10.42.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support = true
  tags = merge(local.tags, { Name = "${local.name}-vpc" })
}
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags = local.tags
}
resource "aws_subnet" "public" {
  count = 2
  vpc_id = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  map_public_ip_on_launch = false
  tags = merge(local.tags, { Name = "${local.name}-public-${count.index + 1}" })
}
resource "aws_subnet" "private" {
  count = 2
  vpc_id = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 10)
  tags = merge(local.tags, { Name = "${local.name}-private-${count.index + 1}" })
}
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route { cidr_block = "0.0.0.0/0", gateway_id = aws_internet_gateway.main.id }
  tags = local.tags
}
resource "aws_route_table_association" "public" {
  count = 2
  subnet_id = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
# One NAT per AZ avoids cross-AZ dependencies; NAT gateways incur hourly costs.
resource "aws_eip" "nat" {
  count = 2
  domain = "vpc"
  tags = local.tags
  depends_on = [aws_internet_gateway.main]
}
resource "aws_nat_gateway" "nat" {
  count = 2
  allocation_id = aws_eip.nat[count.index].id
  subnet_id = aws_subnet.public[count.index].id
  tags = local.tags
  depends_on = [aws_internet_gateway.main]
}
resource "aws_route_table" "private" {
  count = 2
  vpc_id = aws_vpc.main.id
  route { cidr_block = "0.0.0.0/0", nat_gateway_id = aws_nat_gateway.nat[count.index].id }
  tags = local.tags
}
resource "aws_route_table_association" "private" {
  count = 2
  subnet_id = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}
resource "aws_security_group" "alb" {
  name_prefix = "${local.name}-alb-"
  vpc_id = aws_vpc.main.id
  ingress {
    description = "HTTP lab access; use HTTPS + ACM for production"
    from_port = 80
    to_port = 80
    protocol = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port = 0
    to_port = 0
    protocol = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = local.tags
  lifecycle { create_before_destroy = true }
}
resource "aws_security_group" "api" {
  name_prefix = "${local.name}-api-"
  vpc_id = aws_vpc.main.id
  ingress {
    description = "Only the ALB can reach the private instances"
    from_port = 8080
    to_port = 8080
    protocol = "tcp"
    security_groups = [aws_security_group.alb.id]
  }
  egress {
    from_port = 0
    to_port = 0
    protocol = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = local.tags
  lifecycle { create_before_destroy = true }
}
resource "aws_lb" "api" {
  name = substr("${local.name}-alb", 0, 32)
  load_balancer_type = "application"
  internal = false
  security_groups = [aws_security_group.alb.id]
  subnets = aws_subnet.public[*].id
  tags = local.tags
}
resource "aws_lb_target_group" "api" {
  name = substr("${local.name}-api", 0, 32)
  port = 8080
  protocol = "HTTP"
  vpc_id = aws_vpc.main.id
  deregistration_delay = 15
  health_check {
    path = "/health"
    healthy_threshold = 2
    unhealthy_threshold = 2
    interval = 20
    timeout = 5
    matcher = "200"
  }
  tags = local.tags
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.api.arn
  port = 80
  protocol = "HTTP"
  default_action { type = "forward", target_group_arn = aws_lb_target_group.api.arn }
}
data "aws_ami" "al2023" {
  most_recent = true
  owners = ["amazon"]
  filter { name = "name", values = ["al2023-ami-2023.*-x86_64"] }
  filter { name = "virtualization-type", values = ["hvm"] }
}
resource "aws_launch_template" "api" {
  name_prefix = "${local.name}-api-"
  image_id = data.aws_ami.al2023.id
  instance_type = var.instance_type
  vpc_security_group_ids = [aws_security_group.api.id]
  user_data = base64encode(file("${path.module}/user-data.sh"))
  metadata_options { http_endpoint = "enabled", http_tokens = "required" }
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs { volume_size = 8, volume_type = "gp3", encrypted = true }
  }
  tag_specifications {
    resource_type = "instance"
    tags = merge(local.tags, { Name = "${local.name}-api" })
  }
}
resource "aws_autoscaling_group" "api" {
  name = "${local.name}-asg"
  min_size = 2
  max_size = 4
  desired_capacity = 2
  vpc_zone_identifier = aws_subnet.private[*].id
  target_group_arns = [aws_lb_target_group.api.arn]
  health_check_type = "ELB"
  health_check_grace_period = 180
  launch_template {
    id = aws_launch_template.api.id
    version = "$Latest"
  }
  instance_refresh { strategy = "Rolling", preferences { min_healthy_percentage = 50 } }
  tag { key = "Name", value = "${local.name}-api", propagate_at_launch = true }
}
resource "aws_autoscaling_policy" "cpu" {
  name = "${local.name}-cpu-tracking"
  policy_type = "TargetTrackingScaling"
  autoscaling_group_name = aws_autoscaling_group.api.name
  target_tracking_configuration {
    predefined_metric_specification { predefined_metric_type = "ASGAverageCPUUtilization" }
    target_value = 60
  }
}
resource "aws_s3_bucket" "documents" {
  bucket_prefix = "${local.name}-documents-"
  force_destroy = false
  tags = local.tags
}
resource "aws_s3_bucket_public_access_block" "documents" {
  bucket = aws_s3_bucket.documents.id
  block_public_acls = true
  block_public_policy = true
  ignore_public_acls = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "documents" {
  bucket = aws_s3_bucket.documents.id
  rule { apply_server_side_encryption_by_default { sse_algorithm = "AES256" } }
}
resource "aws_s3_bucket_versioning" "documents" {
  bucket = aws_s3_bucket.documents.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_dynamodb_table" "documents" {
  name = "${local.name}-documents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key = "documentId"
  attribute { name = "documentId", type = "S" }
  point_in_time_recovery { enabled = true }
  tags = local.tags
}
resource "aws_sqs_queue" "dlq" {
  name = "${local.name}-failed-events"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled = true
  tags = local.tags
}
resource "aws_sqs_queue" "events" {
  name = "${local.name}-upload-events"
  visibility_timeout_seconds = 180
  sqs_managed_sse_enabled = true
  redrive_policy = jsonencode({ deadLetterTargetArn = aws_sqs_queue.dlq.arn, maxReceiveCount = 3 })
  tags = local.tags
}
data "aws_iam_policy_document" "s3_to_sqs" {
  statement {
    effect = "Allow"
    actions = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.events.arn]
    principals { type = "Service", identifiers = ["s3.amazonaws.com"] }
    condition { test = "ArnEquals", variable = "aws:SourceArn", values = [aws_s3_bucket.documents.arn] }
    condition { test = "StringEquals", variable = "aws:SourceAccount", values = [data.aws_caller_identity.current.account_id] }
  }
}
resource "aws_sqs_queue_policy" "events" {
  queue_url = aws_sqs_queue.events.id
  policy = data.aws_iam_policy_document.s3_to_sqs.json
}
resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.documents.id
  queue { queue_arn = aws_sqs_queue.events.arn, events = ["s3:ObjectCreated:*"] }
  depends_on = [aws_sqs_queue_policy.events]
}
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals { type = "Service", identifiers = ["lambda.amazonaws.com"] }
  }
}
resource "aws_iam_role" "worker" {
  name = "${local.name}-worker-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags = local.tags
}
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role = aws_iam_role.worker.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}
data "aws_iam_policy_document" "worker" {
  statement {
    actions = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.events.arn]
  }
  statement {
    actions = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.documents.arn}/*"]
  }
  statement {
    actions = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.documents.arn]
  }
}
resource "aws_iam_role_policy" "worker" {
  name = "${local.name}-worker-access"
  role = aws_iam_role.worker.id
  policy = data.aws_iam_policy_document.worker.json
}
data "archive_file" "worker" {
  type = "zip"
  source_file = "${path.module}/../lambda/index.mjs"
  output_path = "${path.module}/worker.zip"
}
resource "aws_cloudwatch_log_group" "worker" {
  name = "/aws/lambda/${local.name}-processor"
  retention_in_days = 14
  tags = local.tags
}
resource "aws_lambda_function" "worker" {
  function_name = "${local.name}-processor"
  role = aws_iam_role.worker.arn
  runtime = "nodejs24.x"
  handler = "index.handler"
  filename = data.archive_file.worker.output_path
  source_code_hash = data.archive_file.worker.output_base64sha256
  timeout = 30
  memory_size = 256
  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.documents.name
      BUCKET_NAME = aws_s3_bucket.documents.id
    }
  }
  depends_on = [aws_iam_role_policy.worker, aws_iam_role_policy_attachment.lambda_logs, aws_cloudwatch_log_group.worker]
  tags = local.tags
}
resource "aws_lambda_event_source_mapping" "events" {
  event_source_arn = aws_sqs_queue.events.arn
  function_name = aws_lambda_function.worker.arn
  batch_size = 10
  function_response_types = ["ReportBatchItemFailures"]
}
resource "aws_cloudwatch_metric_alarm" "dlq" {
  alarm_name = "${local.name}-dlq-not-empty"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods = 1
  metric_name = "ApproximateNumberOfMessagesVisible"
  namespace = "AWS/SQS"
  period = 60
  statistic = "Maximum"
  threshold = 0
  alarm_description = "Worker messages failed after retry attempts"
  dimensions = { QueueName = aws_sqs_queue.dlq.name }
  tags = local.tags
}
