data "aws_availability_zones" "available" { state = "available" }
data "aws_ami" "al2023" {
  most_recent = true
  owners = ["amazon"]
  filter { name = "name" values = ["al2023-ami-2023.*-x86_64"] }
  filter { name = "architecture" values = ["x86_64"] }
  filter { name = "virtualization-type" values = ["hvm"] }
}
locals {
  name = "${var.project}-${var.environment}"
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
  tags = { Project = var.project, Environment = var.environment, ManagedBy = "terraform" }
}
resource "aws_vpc" "main" {
  cidr_block = "10.20.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support = true
  tags = merge(local.tags, { Name = "${local.name}-vpc" })
}
resource "aws_internet_gateway" "main" { vpc_id = aws_vpc.main.id tags = local.tags }
resource "aws_subnet" "public" {
  count = 2
  vpc_id = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  map_public_ip_on_launch = true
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
  route { cidr_block = "0.0.0.0/0" gateway_id = aws_internet_gateway.main.id }
  tags = local.tags
}
resource "aws_route_table_association" "public" {
  count = 2
  subnet_id = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
resource "aws_eip" "nat" {
  count = var.enable_nat_gateways ? 2 : 0
  domain = "vpc"
  depends_on = [aws_internet_gateway.main]
  tags = local.tags
}
resource "aws_nat_gateway" "nat" {
  count = var.enable_nat_gateways ? 2 : 0
  allocation_id = aws_eip.nat[count.index].id
  subnet_id = aws_subnet.public[count.index].id
  depends_on = [aws_route_table_association.public]
  tags = local.tags
}
resource "aws_route_table" "private" {
  count = 2
  vpc_id = aws_vpc.main.id
  dynamic "route" {
    for_each = var.enable_nat_gateways ? [1] : []
    content {
      cidr_block = "0.0.0.0/0"
      nat_gateway_id = aws_nat_gateway.nat[count.index].id
    }
  }
  tags = local.tags
}
resource "aws_route_table_association" "private" {
  count = 2
  subnet_id = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}
resource "aws_security_group" "alb" {
  name_prefix = "${local.name}-alb-"
  description = "Public HTTP demo access"
  vpc_id = aws_vpc.main.id
  ingress { description = "HTTP lab endpoint" from_port = 80 to_port = 80 protocol = "tcp" cidr_blocks = ["0.0.0.0/0"] }
  egress { from_port = 0 to_port = 0 protocol = "-1" cidr_blocks = ["0.0.0.0/0"] }
  tags = local.tags
}
resource "aws_security_group" "web" {
  name_prefix = "${local.name}-web-"
  description = "Accept HTTP from the ALB only"
  vpc_id = aws_vpc.main.id
  ingress { from_port = 80 to_port = 80 protocol = "tcp" security_groups = [aws_security_group.alb.id] }
  egress { from_port = 0 to_port = 0 protocol = "-1" cidr_blocks = ["0.0.0.0/0"] }
  tags = local.tags
}
resource "aws_lb" "web" {
  name = "${local.name}-alb"
  internal = false
  load_balancer_type = "application"
  security_groups = [aws_security_group.alb.id]
  subnets = aws_subnet.public[*].id
  drop_invalid_header_fields = true
  tags = local.tags
}
resource "aws_lb_target_group" "web" {
  name = "${local.name}-tg"
  port = 80
  protocol = "HTTP"
  vpc_id = aws_vpc.main.id
  health_check {
    path = "/health"
    healthy_threshold = 2
    unhealthy_threshold = 3
    interval = 30
    matcher = "200"
  }
  tags = local.tags
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port = 80
  protocol = "HTTP"
  default_action { type = "forward" target_group_arn = aws_lb_target_group.web.arn }
}
resource "aws_launch_template" "web" {
  name_prefix = "${local.name}-web-"
  image_id = data.aws_ami.al2023.id
  instance_type = var.instance_type
  vpc_security_group_ids = [aws_security_group.web.id]
  user_data = base64encode(templatefile("${path.module}/userdata.sh", {}))
  metadata_options { http_endpoint = "enabled" http_tokens = "required" }
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs { volume_size = 8 volume_type = "gp3" encrypted = true }
  }
  tag_specifications {
    resource_type = "instance"
    tags = merge(local.tags, { Name = "${local.name}-web" })
  }
}
resource "aws_autoscaling_group" "web" {
  name = "${local.name}-asg"
  min_size = var.min_capacity
  desired_capacity = var.desired_capacity
  max_size = var.max_capacity
  vpc_zone_identifier = aws_subnet.private[*].id
  target_group_arns = [aws_lb_target_group.web.arn]
  health_check_type = "ELB"
  health_check_grace_period = 180
  launch_template { id = aws_launch_template.web.id version = "$Latest" }
  instance_refresh { strategy = "Rolling" preferences { min_healthy_percentage = 50 } }
  tag { key = "Project" value = var.project propagate_at_launch = true }
  depends_on = [aws_nat_gateway.nat]
}
resource "aws_autoscaling_policy" "cpu" {
  name = "${local.name}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.web.name
  policy_type = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification { predefined_metric_type = "ASGAverageCPUUtilization" }
    target_value = 60.0
  }
}
resource "aws_dynamodb_table" "documents" {
  name = "${local.name}-documents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key = "documentId"
  attribute { name = "documentId" type = "S" }
  point_in_time_recovery { enabled = true }
  server_side_encryption { enabled = true }
  tags = local.tags
}
resource "aws_s3_bucket" "documents" {
  bucket_prefix = "${local.name}-uploads-"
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
resource "aws_sqs_queue" "dlq" {
  name = "${local.name}-document-dlq"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled = true
  tags = local.tags
}
resource "aws_sqs_queue" "events" {
  name = "${local.name}-document-events"
  visibility_timeout_seconds = 180
  sqs_managed_sse_enabled = true
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount = 3
  })
  tags = local.tags
}
data "aws_iam_policy_document" "s3_to_sqs" {
  statement {
    effect = "Allow"
    actions = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.events.arn]
    principals { type = "Service" identifiers = ["s3.amazonaws.com"] }
    condition { test = "ArnEquals" variable = "aws:SourceArn" values = [aws_s3_bucket.documents.arn] }
    condition { test = "StringEquals" variable = "aws:SourceAccount" values = [data.aws_caller_identity.current.account_id] }
  }
}
data "aws_caller_identity" "current" {}
resource "aws_sqs_queue_policy" "events" {
  queue_url = aws_sqs_queue.events.id
  policy = data.aws_iam_policy_document.s3_to_sqs.json
}
resource "aws_s3_bucket_notification" "documents" {
  bucket = aws_s3_bucket.documents.id
  queue {
    queue_arn = aws_sqs_queue.events.arn
    events = ["s3:ObjectCreated:*"]
    filter_prefix = "incoming/"
  }
  depends_on = [aws_sqs_queue_policy.events]
}
data "archive_file" "processor" {
  type = "zip"
  source_file = "${path.module}/../../services/processor/handler.py"
  output_path = "${path.module}/processor.zip"
}
resource "aws_iam_role" "processor" {
  name = "${local.name}-processor-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
  tags = local.tags
}
data "aws_iam_policy_document" "processor" {
  statement {
    actions = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.events.arn]
  }
  statement { actions = ["dynamodb:PutItem", "dynamodb:UpdateItem"] resources = [aws_dynamodb_table.documents.arn] }
  statement { actions = ["s3:HeadObject", "s3:GetObject"] resources = ["${aws_s3_bucket.documents.arn}/incoming/*"] }
  statement { actions = ["logs:CreateLogGroup"] resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"] }
  statement { actions = ["logs:CreateLogStream", "logs:PutLogEvents"] resources = ["${aws_cloudwatch_log_group.processor.arn}:*"] }
}
resource "aws_iam_role_policy" "processor" {
  name = "process-documents"
  role = aws_iam_role.processor.id
  policy = data.aws_iam_policy_document.processor.json
}
resource "aws_cloudwatch_log_group" "processor" {
  name = "/aws/lambda/${local.name}-processor"
  retention_in_days = 14
  tags = local.tags
}
resource "aws_lambda_function" "processor" {
  function_name = "${local.name}-processor"
  role = aws_iam_role.processor.arn
  runtime = "python3.12"
  handler = "handler.handler"
  filename = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256
  timeout = 30
  memory_size = 128
  environment { variables = { TABLE_NAME = aws_dynamodb_table.documents.name } }
  depends_on = [aws_iam_role_policy.processor, aws_cloudwatch_log_group.processor]
  tags = local.tags
}
resource "aws_lambda_event_source_mapping" "sqs" {
  event_source_arn = aws_sqs_queue.events.arn
  function_name = aws_lambda_function.processor.arn
  batch_size = 10
  function_response_types = ["ReportBatchItemFailures"]
}
