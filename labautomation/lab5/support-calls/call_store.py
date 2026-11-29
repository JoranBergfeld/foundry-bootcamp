"""Support-call records, partitioned by customer, backed by Azure Table Storage."""

import base64
import json
import re
from datetime import UTC, datetime

from azure.core import MatchConditions
from azure.core.exceptions import ResourceExistsError
from azure.data.tables import UpdateMode

FIELDS = ("title", "description", "status", "resolution", "created_at", "updated_at")
STATUSES = {"open", "in_progress", "resolved", "closed"}


class CallValidationError(ValueError):
    """Invalid caller input with a safe, actionable message."""


class CallConflictError(CallValidationError):
    """A requested call ID already belongs to different content."""


def key(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.@-]{0,119}", value):
        raise CallValidationError("Customer and call IDs must contain 1-120 letters, digits, '.', '_', '@' or '-'")
    return value


def fields(values):
    if not isinstance(values, dict) or not values or set(values) - {"title", "description", "status", "resolution"}:
        raise CallValidationError("Only title, description, status and resolution may be changed")
    for name, value in values.items():
        if not isinstance(value, str) or len(value.encode("utf-8")) > 60000:
            raise CallValidationError(f"{name} must be text smaller than 60 KB")
        if name in {"title", "description"} and not value.strip():
            raise CallValidationError(f"{name} cannot be empty")
        if name == "status" and value not in STATUSES:
            raise CallValidationError("Status must be open, in_progress, resolved or closed")
    return values


def record(entity):
    return {
        "customer_id": entity["PartitionKey"],
        "call_id": entity["RowKey"],
        **{name: entity.get(name, "") for name in FIELDS},
        "etag": entity.metadata["etag"],
    }


def now():
    return datetime.now(UTC).isoformat()


def status_query(status, customer_id):
    fields({"status": status})
    query = "status eq @status"
    parameters = {"status": status}
    if customer_id != "":
        query = "PartitionKey eq @customer and " + query
        parameters["customer"] = key(customer_id)
    return query, parameters


class CallStore:
    def __init__(self, table):
        self.table = table

    def get_call(self, customer_id, call_id):
        return record(self.table.get_entity(key(customer_id), key(call_id)))

    def list_calls(self, customer_id, limit=20, continuation_token=""):
        key(customer_id)
        return self._list_calls(
            "PartitionKey eq @customer",
            {"customer": customer_id},
            {"customer_id": customer_id},
            limit,
            continuation_token,
        )

    def list_calls_by_status(self, status="open", customer_id="", limit=20, continuation_token=""):
        query, parameters = status_query(status, customer_id)
        return {
            "status": status,
            "customer_id": customer_id or None,
            **self._list_calls(
                query, parameters, {"customer_id": customer_id, "status": status}, limit, continuation_token
            ),
        }

    def count_calls_by_status(self, status="open", customer_id=""):
        query, parameters = status_query(status, customer_id)
        # Table Storage has no COUNT query; project keys and consume all pages.
        count = sum(
            1
            for _ in self.table.query_entities(
                query_filter=query,
                parameters=parameters,
                select=["RowKey"],
            )
        )
        return {"status": status, "customer_id": customer_id or None, "count": count}

    def _list_calls(self, query, parameters, scope, limit, continuation_token):
        if type(limit) is not int or not 1 <= limit <= 100:
            raise CallValidationError("limit must be an integer between 1 and 100")
        token = None
        if continuation_token:
            try:
                saved = json.loads(base64.urlsafe_b64decode(continuation_token.encode()))
                if (
                    not isinstance(saved, dict)
                    or {name: value for name, value in saved.items() if name != "token"} != scope
                    or not isinstance(saved["token"], dict)
                ):
                    raise ValueError()
                token = saved["token"]
            except (ValueError, KeyError, TypeError):
                raise CallValidationError("Invalid continuation token for this query scope") from None
        pages = self.table.query_entities(
            query_filter=query,
            parameters=parameters,
            results_per_page=limit,
        ).by_page(continuation_token=token)
        page = next(pages, [])
        result = [record(entity) for entity in page]
        next_token = ""
        if pages.continuation_token:
            next_token = base64.urlsafe_b64encode(
                json.dumps(
                    {
                        **scope,
                        "token": pages.continuation_token,
                    }
                ).encode()
            ).decode()
        return {"calls": result, "continuation_token": next_token}

    def create_call(self, customer_id, call_id, title, description):
        values = fields({"title": title, "description": description})
        entity = {
            "PartitionKey": key(customer_id),
            "RowKey": key(call_id),
            **values,
            "status": "open",
            "resolution": "",
            "created_at": now(),
            "updated_at": now(),
        }
        try:
            self.table.create_entity(entity)
        except ResourceExistsError:
            existing = self.get_call(customer_id, call_id)
            if any(existing[name] != value for name, value in values.items()):
                raise CallConflictError("Call ID is already used for a different support call") from None
        return self.get_call(customer_id, call_id)

    def update_call(self, customer_id, call_id, etag, changes_json):
        if not isinstance(etag, str) or not etag.strip() or etag.strip() == "*":
            raise CallValidationError("Use the exact etag returned by get_call")
        if not isinstance(changes_json, str):
            raise CallValidationError("changes_json must be a JSON object encoded as text")
        values = fields(json.loads(changes_json))
        self.table.update_entity(
            {"PartitionKey": key(customer_id), "RowKey": key(call_id), **values, "updated_at": now()},
            mode=UpdateMode.MERGE,
            etag=etag,
            match_condition=MatchConditions.IfNotModified,
        )
        return self.get_call(customer_id, call_id)

    def delete_call(self, customer_id, call_id, etag, confirm):
        if confirm is not True:
            raise CallValidationError("Deletion requires confirm=true and explicit user approval")
        if not isinstance(etag, str) or not etag.strip() or etag.strip() == "*":
            raise CallValidationError("Use the exact etag returned by get_call")
        self.table.delete_entity(
            key(customer_id),
            key(call_id),
            etag=etag,
            match_condition=MatchConditions.IfNotModified,
        )
        return {"customer_id": customer_id, "call_id": call_id, "deleted": True}


def seed_records(table, path):
    records = json.loads(path.read_text(encoding="utf-8"))
    entities = []
    for item in records:
        fields({name: item[name] for name in ("title", "description", "status", "resolution")})
        for name in ("created_at", "updated_at"):
            timestamp = datetime.fromisoformat(item[name])
            if timestamp.tzinfo is None:
                raise ValueError("Seed timestamps must include a timezone")
        entities.append(
            {
                "PartitionKey": key(item["customer_id"]),
                "RowKey": key(item["call_id"]),
                **{name: item[name] for name in FIELDS},
            }
        )
    if len({(e["PartitionKey"], e["RowKey"]) for e in entities}) != len(entities):
        raise ValueError("Duplicate support-call seed keys")
    created = 0
    for entity in entities:
        try:
            table.create_entity(entity)
            created += 1
        except ResourceExistsError:
            pass
    return {"created": created, "preserved": len(entities) - created}
