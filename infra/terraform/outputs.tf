output "alb_url" {
  value       = "http://\${aws_lb.web.dns_name}"
  description = "Public HTTP demo URL. Not appropriate for production credentials/data."
}
output "uploads_bucket" { value = aws_s3_bucket.uploads.id }
output "documents_table" { value = aws_dynamodb_table.documents.name }
output "lambda_function" { value = aws_lambda_function.processor.function_name }
output "dead_letter_queue_url" { value = aws_sqs_queue.dlq.url }
output "availability_zones" { value = local.azs }
output "vpc_id" { value = aws_vpc.app.id }
