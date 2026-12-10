output "alb_url" { value = "http://${aws_lb.web.dns_name}" description = "HTTP-only lab demonstration; use ACM HTTPS for production" }
output "vpc_id" { value = aws_vpc.main.id }
output "private_subnet_ids" { value = aws_subnet.private[*].id }
output "public_subnet_ids" { value = aws_subnet.public[*].id }
output "upload_bucket_name" { value = aws_s3_bucket.documents.id }
output "document_table_name" { value = aws_dynamodb_table.documents.name }
output "event_queue_url" { value = aws_sqs_queue.events.url }
output "dead_letter_queue_url" { value = aws_sqs_queue.dlq.url }
output "lambda_function_name" { value = aws_lambda_function.processor.function_name }
