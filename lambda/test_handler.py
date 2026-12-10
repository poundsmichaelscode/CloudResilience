import json
import unittest
from unittest.mock import MagicMock

from handler import handle_event


class HandlerTests(unittest.TestCase):
    def test_valid_s3_message(self):
        s3 = MagicMock()
        s3.head_object.return_value = {"ContentLength": 12, "ContentType": "text/plain"}
        table = MagicMock()
        event = {"Records": [{
            "messageId": "msg-1",
            "body": json.dumps({"Records": [{
                "eventName": "ObjectCreated:Put",
                "s3": {"bucket": {"name": "example"}, "object": {
                    "key": "docs%2Fhello.txt", "versionId": "v1"}}
            }]})
        }]}
        self.assertEqual(handle_event(event, s3, table), {"batchItemFailures": []})
        table.put_item.assert_called_once()
        self.assertEqual(table.put_item.call_args.kwargs["Item"]["object_key"], "docs/hello.txt")

    def test_failure_is_retried(self):
        s3 = MagicMock()
        s3.head_object.side_effect = RuntimeError("temporary failure")
        event = {"Records": [{
            "messageId": "msg-2",
            "body": json.dumps({"Records": [{
                "eventName": "ObjectCreated:Put",
                "s3": {"bucket": {"name": "b"}, "object": {"key": "x"}}
            }]})
        }]}
        self.assertEqual(handle_event(event, s3, MagicMock()),
                         {"batchItemFailures": [{"itemIdentifier": "msg-2"}]})

    def test_empty_event(self):
        self.assertEqual(handle_event({"Records": []}, MagicMock(), MagicMock()),
                         {"batchItemFailures": []})


if __name__ == "__main__":
    unittest.main()
