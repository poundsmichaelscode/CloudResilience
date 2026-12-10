terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.0" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Project = "CloudResilience", Environment = var.environment, ManagedBy = "Terraform" }
  }
}

data "aws_availability_zones" "available" { state = "available" }
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter { name = "name", values = ["al2023-ami-2023.*-x86_64"] }
  filter { name = "architecture", values = ["x86_64"] }
  filter { name = "virtualization-type", values = ["hvm"] }
}

locals {
  name = "cloudresilience-\${var.environment}"
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
}

resource "aws_vpc" "app" {
  cidr_block           = "10.40.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags = { Name = "\${local.name}-vpc" }
}
resource "aws_internet_gateway" "app" { vpc_id = aws_vpc.app.id }

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.app.id
  cidr_block              = cidrsubnet(aws_vpc.app.cidr_block, 8, count.index)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false
  tags = { Name = "\${local.name}-public-\${count.index + 1}" }
}
resource "aws_subnet" "private" {
  count                   = 2
  vpc_id                  = aws_vpc.app.id
  cidr_block              = cidrsubnet(aws_vpc.app.cidr_block, 8, count.index + 10)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false
  tags = { Name = "\${local.name}-private-\${count.index + 1}" }
}
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.app.id
  route { cidr_block = "0.0.0.0/0", gateway_id = aws_internet_gateway.app.id }
}
resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
# Private instances require no Internet egress: the web demo uses Python shipped in AL2023.
resource "aws_route_table" "private" { vpc_id = aws_vpc.app.id }
resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "alb" {
  name_prefix = "\${local.name}-alb-"
  vpc_id      = aws_vpc.app.id
  ingress { description = "HTTP demo only", from_port = 80, to_port = 80, protocol = "tcp", cidr_blocks = ["0.0.0.0/0"] }
  egress  { from_port = 8080, to_port = 8080, protocol = "tcp", security_groups = [aws_security_group.web.id] }
  lifecycle { create_before_destroy = true }
}
resource "aws_security_group" "web" {
  name_prefix = "\${local.name}-web-"
  vpc_id      = aws_vpc.app.id
  ingress { from_port = 8080, to_port = 8080, protocol = "tcp", security_groups = [aws_security_group.alb.id] }
  lifecycle { create_before_destroy = true }
}

resource "aws_lb" "web" {
  name               = "\${local.name}-alb"
  internal           = false
  load_balancer_type = "application"
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb.id]
  drop_invalid_header_fields = true
}
resource "aws_lb_target_group" "web" {
  name     = "\${local.name}-tg"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = aws_vpc.app.id
  health_check { path = "/health", healthy_threshold = 2, unhealthy_threshold = 2, interval = 30 }
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"
  default_action { type = "forward", target_group_arn = aws_lb_target_group.web.arn }
}
resource "aws_launch_template" "web" {
  name_prefix   = "\${local.name}-"
  image_id      = data.aws_ami.al2023.id
  instance_type = var.instance_type
  user_data     = filebase64("\${path.module}/userdata.sh")
  metadata_options { http_tokens = "required", http_endpoint = "enabled" }
  monitoring { enabled = true }
  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.web.id]
  }
  tag_specifications {
    resource_type = "instance"
    tags = { Name = "\${local.name}-web" }
  }
}
resource "aws_autoscaling_group" "web" {
  name                      = "\${local.name}-asg"
  min_size                  = 2
  desired_capacity          = 2
  max_size                  = 4
  vpc_zone_identifier       = aws_subnet.private[*].id
  health_check_type         = "ELB"
  health_check_grace_period = 180
  target_group_arns         = [aws_lb_target_group.web.arn]
  launch_template { id = aws_launch_template.web.id, version = "$Latest" }
  instance_refresh { strategy = "Rolling", preferences { min_healthy_percentage = 50 } }
}
resource "aws_autoscaling_policy" "cpu" {
  name                   = "\${local.name}-cpu"
  autoscaling_group_name = aws_autoscaling_group.web.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification { predefined_metric_type = "ASGAverageCPUUtilization" }
    target_value = 60.0
  }
}

resource "aws_s3_bucket" "uploads" {
  bucket_prefix = "\${local.name}-uploads-"
  force_destroy = false
}
resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  block_public_acls = true
  block_public_policy = true
  ignore_public_acls = true
  restrict_public_buckets = true
}
resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule { apply_server_side_encryption_by_default { sse_algorithm = "AES256" } }
}
resource "aws_s3_bucket_versioning" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_dynamodb_table" "documents" {
  name         = "\${local.name}-documents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "document_id"
  attribute { name = "document_id", type = "S" }
  point_in_time_recovery { enabled = true }
  server_side_encryption { enabled = true }
}
resource "aws_sqs_queue" "dlq" {
  name                      = "\${local.name}-uploads-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}
resource "aws_sqs_queue" "uploads" {
  name                       = "\${local.name}-uploads"
  visibility_timeout_seconds = 180
  message_retention_seconds  = 345600
  sqs_managed_sse_enabled    = true
  redrive_policy = jsonencode({ deadLetterTargetArn = aws_sqs_queue.dlq.arn, maxReceiveCount = 4 })
}
data "aws_iam_policy_document" "s3_to_sqs" {
  statement {
    sid = "AllowUploadsBucket"
    actions = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.uploads.arn]
    principals { type = "Service", identifiers = ["s3.amazonaws.com"] }
    condition { test = "ArnEquals", variable = "aws:SourceArn", values = [aws_s3_bucket.uploads.arn] }
    condition { test = "StringEquals", variable = "aws:SourceAccount", values = [data.aws_caller_identity.current.account_id] }
  }
}
data "aws_caller_identity" "current" {}
resource "aws_sqs_queue_policy" "uploads" {
  queue_url = aws_sqs_queue.uploads.id
  policy = data.aws_iam_policy_document.s3_to_sqs.json
}
resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  queue {
    queue_arn = aws_sqs_queue.uploads.arn
    events    = ["s3:ObjectCreated:*"]
  }
  depends_on = [aws_sqs_queue_policy.uploads]
}

data "archive_file" "lambda" {
  type        = "zip"
  source_file = "\${path.module}/../../lambda/handler.py"
  output_path = "\${path.module}/lambda.zip"
}
resource "aws_iam_role" "lambda" {
  name = "\${local.name}-processor"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}
resource "aws_iam_role_policy" "lambda" {
  name = "\${local.name}-processor-permissions"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"], Resource = aws_sqs_queue.uploads.arn },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:GetObjectVersion"], Resource = "\${aws_s3_bucket.uploads.arn}/*" },
      { Effect = "Allow", Action = ["dynamodb:PutItem"], Resource = aws_dynamodb_table.documents.arn },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "\${aws_cloudwatch_log_group.lambda.arn}:*" }
    ]
  })
}
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/\${local.name}-processor"
  retention_in_days = 14
}
resource "aws_lambda_function" "processor" {
  function_name    = "\${local.name}-processor"
  role             = aws_iam_role.lambda.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256
  timeout          = 30
  memory_size      = 128
  reserved_concurrent_executions = 5
  environment {
    variables = { TABLE_NAME = aws_dynamodb_table.documents.name }
  }
  depends_on = [aws_iam_role_policy.lambda, aws_cloudwatch_log_group.lambda]
}
resource "aws_lambda_event_source_mapping" "uploads" {
  event_source_arn        = aws_sqs_queue.uploads.arn
  function_name           = aws_lambda_function.processor.arn
  batch_size              = 5
  function_response_types = ["ReportBatchItemFailures"]
}
resource "aws_cloudwatch_metric_alarm" "dlq" {
  alarm_name          = "\${local.name}-dlq-has-messages"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  dimensions          = { QueueName = aws_sqs_queue.dlq.name }
  alarm_description   = "Investigate failed document processing events in the DLQ."
}
