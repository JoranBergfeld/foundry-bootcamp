import base64
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from azure.core import MatchConditions
from azure.core.exceptions import ResourceExistsError, ServiceRequestError
from azure.data.tables import TableEntity

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "labautomation" / "lab5" / "support-calls"))
import function_app  # noqa: E402
from call_store import CallConflictError, CallStore, CallValidationError, seed_records  # noqa: E402


class SupportCallsTests(unittest.TestCase):
    def test_seed_preserves_existing_records_on_every_start(self):
        table = Mock()
        table.create_entity.side_effect = ResourceExistsError("existing")
        result = seed_records(table, ROOT / "labs" / "05-integrate" / "data" / "call-records" / "seed.json")
        self.assertEqual(result, {"created": 0, "preserved": 40})
        table.update_entity.assert_not_called()
        table.upsert_entity.assert_not_called()

    def test_create_retry_does_not_replace_a_conflicting_record(self):
        table = Mock()
        table.create_entity.side_effect = ResourceExistsError("existing")
        entity = TableEntity(PartitionKey="customer", RowKey="CALL-1", title="Existing", description="Different")
        entity._metadata = {"etag": '"1"'}
        table.get_entity.return_value = entity
        with self.assertRaises(CallConflictError):
            CallStore(table).create_call("customer", "CALL-1", "New", "New description")
        table.update_entity.assert_not_called()

    def test_pagination_token_cannot_cross_customers(self):
        table = Mock()
        token = base64.urlsafe_b64encode(json.dumps({"customer_id": "other", "token": {}}).encode()).decode()
        with self.assertRaises(CallValidationError):
            CallStore(table).list_calls("customer", continuation_token=token)
        table.query_entities.assert_not_called()

    def test_writes_require_exact_etag_and_explicit_delete_confirmation(self):
        table = Mock()
        store = CallStore(table)
        for etag in ("", "*"):
            with self.assertRaises(CallValidationError):
                store.update_call("customer", "CALL-1", etag, '{"status":"resolved"}')
        with self.assertRaises(CallValidationError):
            store.delete_call("customer", "CALL-1", '"1"', False)
        table.update_entity.assert_not_called()
        table.delete_entity.assert_not_called()
        store.delete_call("customer", "CALL-1", '"1"', True)
        self.assertEqual(table.delete_entity.call_args.kwargs["match_condition"], MatchConditions.IfNotModified)
        self.assertEqual(table.delete_entity.call_args.kwargs["etag"], '"1"')

    def test_uncertain_write_is_not_marked_retryable(self):
        backend = Mock()
        backend.update_call.side_effect = ServiceRequestError("private storage details")
        with patch.object(function_app, "store", return_value=backend):
            result = function_app.run_tool("update_call", "customer", "CALL-1", '"1"', '{"status":"resolved"}')
        error = json.loads(result.content[0].text)["error"]
        self.assertTrue(result.isError)
        self.assertEqual(error["code"], "WRITE_OUTCOME_UNKNOWN")
        self.assertFalse(error["retryable"])
        self.assertNotIn("private storage details", result.content[0].text)


if __name__ == "__main__":
    unittest.main()
