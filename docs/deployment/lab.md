# AWS lab deployment and evidence

**Not yet deployed.** Deploying incurs recurring EC2, ALB, NAT, S3, DynamoDB and data transfer charges. Check AWS budget and pricing first: https://calculator.aws/ . Use a dedicated lab account with least-privilege access. Never commit credentials or Terraform state.

## Prerequisites

- Terraform >= 1.6; AWS CLI v2 authenticated to an account with appropriate rights.
- Python 3.12 and `pip install -r services/processor/requirements-dev.txt` for tests.
- Two available AZs in your chosen region; default region `eu-west-1`.

## Validate locally

```bash
python3 -m unittest discover -s services/processor -p 'test_*.py'
cd infra/terraform
terraform init
terraform fmt -check
terraform validate
terraform plan -out=tfplan
```

Terraform state is local for this lab. For team/production deployment, configure remote encrypted S3 backend + lockfile and restricted IAM/OIDC before applying.

## Provision and verify

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars
aws sts get-caller-identity
terraform plan -out=tfplan
# Inspect all expected resources and charges, then:
terraform apply tfplan
terraform output
curl "$(terraform output -raw alb_url)/health"
BUCKET=$(terraform output -raw upload_bucket_name)
printf 'CloudResilience test document\n' > /tmp/cloudresilience-example.txt
aws s3 cp /tmp/cloudresilience-example.txt "s3://$BUCKET/incoming/example.txt"
```

Wait for the asynchronous event flow to complete, then verify the DynamoDB table (`terraform output -raw document_table_name`), Lambda CloudWatch logs, and SQS queue/dead-letter queue. Upload a new object name for each demonstration, or note that S3 bucket versioning creates a new record for the new version. To show AZ failure recovery, use the EC2 ASG instance distribution and target health screens; **do not** claim demonstrated recovery until tested. To demonstrate scaling, run a controlled CPU load in a test account while monitoring ASG capacity and alarm/metrics. Capture redacted screenshots of ALB healthy targets in both AZs, the scaling policy, Lambda invocation, DynamoDB row, queue metrics and the Terraform plan/apply summary.

## Tear down

S3 versioning plus `force_destroy=false` deliberately prevents destroying a non-empty bucket. Before destructive cleanup, review retention requirements and explicitly remove *all object versions and delete markers* using the AWS console or CLI, then:

```bash
cd infra/terraform
terraform plan -destroy
terraform destroy
```

Review any residual resources, especially S3 data, log groups and NAT Elastic IPs.

## Production upgrades

Add Route 53/ACM HTTPS listener, AWS WAF, Cognito/OIDC authorization, TypeScript API with scoped presigned uploads, robust upload validation/scanning, encrypted remote Terraform state, GitHub Actions OIDC, alarms and dashboards, load tests and cost thresholds.
