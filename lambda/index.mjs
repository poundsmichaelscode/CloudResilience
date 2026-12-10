import { DynamoDBClient, PutItemCommand } from "@aws-sdk/client-dynamodb";

const dynamo = new DynamoDBClient({});
const table = process.env.TABLE_NAME;
const bucket = process.env.BUCKET_NAME;

export async function handler(event) {
  if (!table || !bucket) throw new Error("Missing TABLE_NAME or BUCKET_NAME");
  const batchItemFailures = [];
  for (const message of event.Records ?? []) {
    try {
      const payload = JSON.parse(message.body);
      // S3 emits occasional test events without Records.
      for (const record of payload.Records ?? []) {
        const key = decodeURIComponent(record.s3.object.key.replace(/\+/g, " "));
        const eventBucket = record.s3.bucket.name;
        if (eventBucket !== bucket) throw new Error("Unexpected S3 bucket");
        const versionId = record.s3.object.versionId ?? "";
        const documentId = `${eventBucket}/${key}/${versionId || record.s3.object.eTag || "unversioned"}`;
        try {
          await dynamo.send(new PutItemCommand({
            TableName: table,
            Item: {
              documentId: { S: documentId },
              bucket: { S: eventBucket },
              objectKey: { S: key },
              versionId: { S: versionId },
              status: { S: "COMPLETED" },
              processedAt: { S: new Date().toISOString() },
              sizeBytes: { N: String(record.s3.object.size ?? 0) },
            },
            ConditionExpression: "attribute_not_exists(documentId)",
          }));
          console.log(JSON.stringify({ event: "document_recorded", documentId }));
        } catch (error) {
          if (error.name === "ConditionalCheckFailedException") {
            console.log(JSON.stringify({ event: "duplicate_ignored", documentId }));
          } else {
            throw error;
          }
        }
      }
    } catch (error) {
      console.error(JSON.stringify({ event: "record_failed", messageId: message.messageId, error: String(error) }));
      batchItemFailures.push({ itemIdentifier: message.messageId });
    }
  }
  return { batchItemFailures };
}
