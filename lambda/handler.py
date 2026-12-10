"""S3 -> SQS -> Lambda -> DynamoDB upload metadata processor.

Messages are delivered at least once. A versioned S3 object uniquely identifies a
record, and conditional writes ensure replayed events are harmless.
"""
import json
import logging
import os
from datetime import datetime, timezone
from urllib.parse import unquote_plus

import boto3
from botocore.exceptions import ClientError

LOG = logging.getLogger(__name__)
LOG.setLevel(logging.INFO)


def process_s3_record(record, s3, table):
    if not record.get("eventName", "").startswith("ObjectCreated:"):
        return
    bucket = record["s3"]["bucket"]["name"]
    key = unquote_plus(record["s3"]["object"]["key"])
    version_id = record["s3"]["object"].get("versionId")
    document_id = f"{bucket}/{key}/{version_id or 'unversioned'}"
    options = {"Bucket": bucket, "Key": key}
    if version_id:
        options["VersionId"] = version_id
    metadata = s3.head_object(**options)
    item = {
        "document_id": document_id,
        "bucket": bucket,
        "object_key": key,
        "version_id": version_id or "",
        "size_bytes": int(metadata["ContentLength"]),
        "content_type": metadata.get("ContentType", "application/octet-stream"),
        "status": "COMPLETED",
        "processed_at": datetime.now(timezone.utc).isoformat(),
    }
    try:
        table.put_item(Item=item, ConditionExpression="attribute_not_exists(document_id)")
        LOG.info("Processed upload: %s", document_id)
    except ClientError as exc:
        if exc.response.get("Error", {}).get("Code") == "ConditionalCheckFailedException":
            LOG.info("Duplicate event ignored: %s", document_id)
            return
        raise


def handle_event(event, s3, table):
    failures = []
    for sqs_record in event.get("Records", []):
        try:
            body = json.loads(sqs_record["body"])
            for s3_record in body.get("Records", []):
                process_s3_record(s3_record, s3, table)
        except Exception:
            LOG.exception("Unable to process SQS message")
            failures.append({"itemIdentifier": sqs_record["messageId"]})
    return {"batchItemFailures": failures}


def lambda_handler(event, context):
    s3 = boto3.client("s3")
    table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
    return handle_event(event, s3, table)
