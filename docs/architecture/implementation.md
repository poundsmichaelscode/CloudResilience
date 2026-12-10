# Implemented architecture — code only (not yet deployed)

## Components

- VPC 10.20.0.0/16, two public + two private subnets spread across two available AZs.
- Internet Gateway and one NAT gateway **per AZ** for private instance outbound internet access and bootstrap. NAT can be a substantial ongoing cost.
- Internet-facing HTTP ALB with /health checks; EC2 instances in private subnets, minimum two, ASG CPU target tracking at 60%, max four.
- A private encrypted, versioned S3 bucket, S3 ObjectCreated events under `incoming/`, SQS standard queue with DLQ, Python Lambda batch-failure handling, DynamoDB on-demand document metadata with PITR.
- CloudWatch Lambda logs for 14 days, limited IAM permissions, EC2 IMDSv2 required.

## Event flow

Upload to `s3://BUCKET/incoming/example.txt` -> S3 emits event to SQS -> Lambda polls SQS -> Lambda HEADs the object version -> conditional DynamoDB insert, keyed by bucket/key/version (or sequencer). Replayed messages do not duplicate records. Non-S3 or wrong-prefix events are ignored.

## Boundaries

The EC2 web tier serves **static lab HTML**, not the previously proposed authenticated TypeScript upload API. Uploads are currently performed with AWS CLI by an authorized user, not by a presigned-URL endpoint. The Lambda implementation is Python 3.12 to keep lab packaging dependency-free; replacing it with TypeScript can be a later milestone. ALB serves HTTP **only** for the lab; TLS + ACM, authentication, WAF, alerting, full IAM and upload-validation policies must be implemented before handling real users or sensitive documents. Two AZs protect against a single-AZ instance failure, not regional outages.

## Resilience limitations

S3 notifications/SQS standard delivery may duplicate or reorder events; processing is idempotent per S3 object version or sequencer. Failed SQS messages are retried up to three receives and then move to the DLQ. S3 versioning preserves overwritten versions but requires lifecycle/cost planning. The lab does not enforce size/type restrictions or malware scanning. Do not treat the PROCESSED status as evidence of content validation.

## Why no direct Lambda VPC networking?

The event consumer uses managed S3, SQS and DynamoDB from outside the VPC. This avoids NAT/ENI dependencies for Lambda while the EC2 tier separately demonstrates multi-AZ subnet placement.
