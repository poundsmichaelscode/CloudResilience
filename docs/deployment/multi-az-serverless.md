# CloudResilience — multi-AZ and serverless deployment

## Implemented in this branch

- Two-AZ VPC: public subnets for ALB/NAT and private subnets for EC2 instances.
- Public HTTP application load balancer with private EC2 Auto Scaling group (min 2, desired 2, max 4) and target-tracking policy (60% average CPU).
- Amazon Linux 2023 bootstraps a lightweight Python web service on port 8080; `/` and `/health` are available.
- Private S3 bucket with blocked public access, encryption and versioning.
- S3 ObjectCreated -> SQS -> Lambda (Node.js 24) -> DynamoDB pay-per-request.
- SQS dead-letter queue, partial batch failures, DynamoDB conditional idempotent writes, log retention and DLQ CloudWatch alarm.

**Scope note:** The EC2 web tier is a health/demo app, **not yet** the planned authenticated upload API. The Lambda currently stores S3 object-event metadata as COMPLETED; it does not inspect, validate, scan or parse document contents. Upload authorization, Cognito/OIDC, full document workflows, TLS, automated tests, and GitHub Actions OIDC deployment are future work. No provisioning or AWS verification is claimed here.

## Architecture

```mermaid
flowchart TB
    Client[Browser] -->|HTTP lab only| ALB[Application Load Balancer]
    subgraph VPC[10.42.0.0/16 — two availability zones]
      ALB --> APIA[Private EC2, AZ A]
      ALB --> APIB[Private EC2, AZ B]
      ASG[EC2 Auto Scaling 2–4 instances] -.-> APIA
      ASG -.-> APIB
      NATA[NAT AZ A] --> APIA
      NATB[NAT AZ B] --> APIB
    end
    Client -->|AWS CLI object upload for demo| S3[(Private S3 bucket)]
    S3 --> SQS[SQS standard queue]
    SQS --> Lambda[Lambda processor]
    SQS -.after retries.-> DLQ[Dead-letter queue]
    Lambda --> DB[(DynamoDB on-demand)]
    Lambda --> CW[CloudWatch logs]
```

**S3, SQS, Lambda and DynamoDB are AWS-managed regional services**, not resources placed in either VPC subnet. The Lambda does not require VPC attachment for this design.

## Before deploying — prerequisites and security

1. AWS account with billing alerts and sufficient IAM permissions, Terraform >=1.6, AWS CLI v2.
2. Choose an AWS region with 2 supported AZs; default is `eu-west-1`.
3. Configure AWS credentials without storing access keys in git, e.g. `aws configure sso` and `export AWS_PROFILE=<your-profile>`.
4. Inspect IAM permissions, account/region, cost and instance quotas before running `apply`.
5. This lab has a **public HTTP-only ALB**; do not send personal documents or credentials through the demonstration website. Add ACM HTTPS, HTTP redirect, authentication, rate limiting and WAF for production.
6. Two NAT gateways, two running EC2 instances, the ALB and other services **incur costs** while running. Review https://calculator.aws/ for your region before deployment.

## Terraform deployment

```bash
git checkout feat/multi-az-serverless-foundation
cd infra
cp terraform.tfvars.example terraform.tfvars
aws sts get-caller-identity
terraform init
terraform fmt -recursive
terraform validate
terraform plan -out=tfplan
# Review resource list, monthly cost estimate and account carefully first.
terraform apply tfplan
terraform output
```

Note: This lab uses **local Terraform state**, which must stay out of git. For a team/shared deployment, migrate state to an S3 backend with appropriate access controls and locking before collaborating.

## Functional verification

```bash
cd infra
curl -fsS "$(terraform output -raw alb_url)/health"
BUCKET="$(terraform output -raw bucket_name)"
TABLE="$(terraform output -raw dynamodb_table_name)"
printf 'cloud resilience demo\n' > /tmp/cloudresilience-demo.txt
aws s3 cp /tmp/cloudresilience-demo.txt "s3://$BUCKET/demo/hello.txt"
# SQS/Lambda may take some seconds to process; check logs or query DynamoDB.
aws dynamodb scan --table-name "$TABLE" --limit 10
aws lambda list-event-source-mappings --function-name "$(terraform output -raw lambda_function_name)"
```

Expected: ALB eventually responds HTTP 200 with status ok. After the S3 upload triggers an event and Lambda processes it, DynamoDB contains an item with `status = COMPLETED` and `objectKey = demo/hello.txt`. Retry events for the same object version are ignored by a conditional write. The scan is for lab inspection only; production APIs should use key-based queries.

### Multi-AZ and scaling evidence

- Confirm two public and two private subnet IDs using Terraform outputs and inspect subnet Availability Zone assignments.
- In the EC2 console, verify two healthy targets in the ALB target group and desired capacity of two.
- Use safe, controlled load testing to observe target-tracking CPU scaling, or demonstrate ASG recovery by terminating a **managed lab instance** and watching it be replaced.
- Collect redacted screenshots of VPC, subnets, ALB targets, ASG capacity, Lambda trigger, SQS queue/DLQ, DynamoDB item and CloudWatch metrics.

## Cleanup

**Important:** S3 bucket `force_destroy = false`, so it must be emptied explicitly before Terraform destroy if you uploaded test files. Versioned buckets retain versions and delete markers, and nonempty buckets intentionally block destruction. Confirm there is no data to retain.

```bash
cd infra
terraform plan -destroy
# Empty the test bucket and its object versions only after confirming the data can be deleted.
# Then:
terraform destroy
```

Verify all NAT gateways, EIPs, EC2 instances, ALB, S3 objects and other billable resources are removed from the intended AWS account and region. Monitor billing afterward.

## Outstanding hardening

Implement authenticated upload initiation / status API, S3 presigned uploads, strict MIME/size validation, malware scanning where required, TLS and custom domain, least-privilege API instance IAM role, CloudWatch dashboard and SNS alarm notifications, integration tests, remote-state backend, CI with OIDC, load testing and documented RTO/RPO. For production, validate standby/AZ capacity, improve secrets management, and consider regional recovery.
