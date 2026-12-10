# CloudResilience AWS Terraform deployment

This is a **demo/lab**, not production-ready. It deploys real billable AWS resources:
an internet-facing ALB, two EC2 instances, S3, SQS, Lambda, DynamoDB,
CloudWatch and related networking. The EC2 fleet runs in private subnets
without NAT. It serves a simple public read-only HTTP demonstration endpoint.

## Prerequisites

- AWS account, appropriate IAM permissions and AWS CLI v2 login
- Terraform 1.6+ and AWS provider access
- Region with two AZs and available t3.micro capacity
- A cost budget and billing alarms configured in AWS first

## Deploy

```bash
cd infra/terraform
aws sts get-caller-identity
terraform init
terraform fmt -check
terraform validate
terraform plan -out=cloudresilience.tfplan
# Inspect the plan and potential charges BEFORE approving deployment.
terraform apply cloudresilience.tfplan
terraform output
curl "$(terraform output -raw alb_url)/health"
```

The private subnet instances intentionally have no NAT gateway or public IP.
The ALB has an HTTP-only demo listener. For a real application, configure ACM,
HTTPS:443, HTTP-to-HTTPS redirect, DNS, authentication and WAF as needed.
The current web demo does not implement upload initiation or status lookup APIs.
The Lambda workflow is independent of the web demo.

## Exercise the Lambda pipeline

```bash
BUCKET=$(terraform output -raw uploads_bucket)
TABLE=$(terraform output -raw documents_table)
printf 'CloudResilience test file\n' > /tmp/cloudresilience-demo.txt
aws s3 cp /tmp/cloudresilience-demo.txt "s3://$BUCKET/demo/test.txt"
# Wait for event processing, then inspect recent DynamoDB records:
aws dynamodb scan --table-name "$TABLE" --max-items 10
```

S3 versioning is enabled; each new version gets a separate DynamoDB record.
SQS may deliver an event more than once; Lambda uses conditional writes to avoid
duplicate metadata records. Failed SQS messages retry and then enter the DLQ.
A CloudWatch alarm tracks visible DLQ messages, but no notification subscription is
configured. S3 objects are **not** malware-scanned or content-validated.
Avoid sensitive uploads and publicly shareable credentials.

## Local Lambda tests

```bash
python -m pip install boto3
cd ../../lambda
python -m unittest -v test_handler.py
```

## Teardown and cost control

The bucket has `force_destroy = false`: delete **all object versions and delete
markers** before `terraform destroy`. DynamoDB PITR is enabled; review retention
and billing. Remove test data, then:

```bash
terraform destroy
```

Use remote encrypted Terraform state with locking for team usage; local state is
appropriate only for a controlled personal lab and must never be committed.
Do not commit generated lambda.zip, .terraform directories, plans or credentials.
