# CloudResilience

Production-minded AWS event-driven document processing platform, built incrementally with evidence-driven engineering.

## Status

**Phase 2 — AWS lab implementation committed, not deployed.** Terraform defines multi-AZ networking, ALB/EC2 Auto Scaling, and S3/SQS/Lambda/DynamoDB processing. No AWS resources have been provisioned and no live high-availability claims have been verified.

## Business problem

Provide secure document upload initiation and processing status APIs, direct-to-S3 uploads, asynchronous validation and metadata processing, and reliable status tracking.

## Architecture and current lab implementation

Clients -> HTTPS ALB -> stateless TypeScript API on EC2 Auto Scaling (two AZs) -> DynamoDB + S3 presigned upload. S3 ObjectCreated -> SQS standard queue -> Python 3.12 Lambda processor -> DynamoDB. The current EC2 lab tier serves static Nginx HTML; the TypeScript API and presigned upload flow remain future milestones. SQS DLQ retains failed messages. CloudWatch monitors the components.

See [architecture](docs/architecture/overview.md), [requirements](docs/requirements/requirements.md), [threat model](docs/security/threat-model.md), [ADR](docs/adr/0001-architecture-decisions.md), and [cost decisions](docs/cost/cost-strategy.md).

## Implementation and deployment

- [Terraform source](infra/terraform/main.tf) and [lab variables](infra/terraform/terraform.tfvars.example)
- [Lambda processor](services/processor/handler.py) and [unit tests](services/processor/test_handler.py)
- [Implemented architecture and limitations](docs/architecture/implementation.md)
- [Step-by-step lab deployment and cleanup](docs/deployment/lab.md)

Run `python3 -m unittest discover -s services/processor -p 'test_*.py'` after installing the dev dependencies. Before any AWS apply run `terraform init`, `terraform fmt`, `terraform validate`, and `terraform plan` in `infra/terraform`. Both NAT gateways and ALB/EC2 incur charges.

## Initial engineering decisions

- AWS `eu-west-1` as a proposed region, subject to account availability and cost assessment.
- TypeScript/Node.js API is planned; the first lab uses Nginx for the EC2 web tier and a Python Lambda event processor.
- Terraform modules, separate environments, remote state and locking, implemented in later phases.
- SQS standard delivery is at least once; idempotency and event ordering must be handled explicitly.
- No hardcoded secrets; use OIDC federation for GitHub Actions deployment.

## Project phases

1. Project foundation and design (complete)
2. AWS IAM, tools, Terraform and GitHub OIDC
3. VPC and two-AZ networking (Terraform authored; pending apply and validation)
4. EC2 ASG and ALB (Terraform authored; pending apply and validation)
5. API and containerization
6. S3 presigned uploads
7. Lambda and DynamoDB (code authored; pending deployment tests)
8. SQS retries, DLQ and idempotency
9. Terraform modules and environments
10. GitHub Actions pipelines
11. Security hardening
12. CloudWatch monitoring and SLOs
13. Load and resilience testing
14. Disaster recovery and runbooks
15. Cost review and final evidence

## Safety and cost

Do not create chargeable infrastructure without reviewing costs. Lab resources should be destroyed when not needed. Do not put credentials, Terraform state, or real user documents into git.

## Verify Phase 1

```bash
git status --short
find docs -type f | sort
```

## License

No license has been selected yet. Choose one deliberately before publishing reusable code.
