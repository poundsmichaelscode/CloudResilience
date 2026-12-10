import json
import os
import unittest
from unittest.mock import MagicMock, patch
from botocore.exceptions import ClientError
from handler import process_record, handler


class ProcessorTests(unittest.TestCase):
    def setUp(self):
        os.environ["TABLE_NAME"] = "test-documents"
        self.db = MagicMock()
        self.s3 = MagicMock()
        self.s3.head_object.return_value = {"ContentLength": 42, "ContentType": "text/plain"}
        self.record = {
            "messageId": "m1",
            "body": json.dumps({"Records": [{
                "eventName": "ObjectCreated:Put",
                "s3": {
                    "bucket": {"name": "sample"},
                    "object": {"key": "incoming/test+file.txt", "versionId": "v1"}
                }
            }]})
        }

    def test_document_metadata_saved(self):
        process_record(self.record, self.db, self.s3)
        self.s3.head_object.assert_called_once_with(Bucket="sample", Key="incoming/test file.txt", VersionId="v1")
        self.db.Table.return_value.put_item.assert_called_once()

    def test_duplicate_is_idempotent(self):
        self.db.Table.return_value.put_item.side_effect = ClientError(
            {"Error": {"Code": "ConditionalCheckFailedException", "Message": "exists"}}, "PutItem")
        process_record(self.record, self.db, self.s3)

    @patch("handler.process_record", side_effect=RuntimeError("failed"))
    def test_partial_batch_failure(self, _):
        self.assertEqual(handler({"Records": [self.record]}, None), {"batchItemFailures": [{"itemIdentifier": "m1"}]})


if __name__ == "__main__":
    unittest.main()
