"""S3 -> SQS -> Lambda -> DynamoDB: idempotent document metadata processor."""
import json
import logging
import os
from urllib.parse import unquote_plus

import boto3
from botocore.exceptions import ClientError

logger = logging.getLogger(__name__)
logger.setLevel(logging.INFO)


def process_record(record, dynamodb=None, s3=None):
    dynamodb = dynamodb or boto3.resource("dynamodb")
    s3 = s3 or boto3.client("s3")
    table = dynamodb.Table(os.environ["TABLE_NAME"])
    envelope = json.loads(record["body"])
    for event in envelope.get("Records", []):
        if not event.get("eventName", "").startswith("ObjectCreated:"):
            continue
        bucket = event["s3"]["bucket"]["name"]
        key = unquote_plus(event["s3"]["object"]["key"])
        if not key.startswith("incoming/"):
            continue
        # Versioned S3 writes have stable event identity, even when a key is overwritten.
        version_id = event["s3"]["object"].get("versionId")
        event_identity = version_id or event["s3"]["object"].get("sequencer")
        if not event_identity:
            raise ValueError("Missing S3 event identity")
        document_id = f"{bucket}/{key}/{event_identity}"
        head_args = {"Bucket": bucket, "Key": key}
        if version_id:
            head_args["VersionId"] = version_id
        metadata = s3.head_object(**head_args)
        try:
            table.put_item(
                Item={
                    "documentId": document_id,
                    "bucket": bucket,
                    "objectKey": key,
                    "versionId": version_id or "",
                    "status": "PROCESSED",
                    "sizeBytes": metadata["ContentLength"],
                    "contentType": metadata.get("ContentType", "application/octet-stream"),
                },
                ConditionExpression="attribute_not_exists(documentId)",
            )
        except ClientError as exc:
            if exc.response.get("Error", {}).get("Code") != "ConditionalCheckFailedException":
                raise
            logger.info("Duplicate event skipped", extra={"document_id": document_id})
        logger.info("Document processed: %s", document_id)


def handler(event, context):
    failures = []
    for record in event.get("Records", []):
        try:
            process_record(record)
        except Exception:
            logger.exception("Failed SQS record %s", record.get("messageId"))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
