"""A minimal in-memory stand-in for the slice of `firestore.AsyncClient` that FirestoreStore
uses. Transactions are serialised with one lock, buffer their writes until commit, and
reject reads after writes, as Firestore does. It checks FirestoreStore's logic, not the
real client's wire behaviour: run the suite against the emulator for that."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Awaitable, Callable
from typing import Any

from google.cloud import firestore


class FakeSnapshot:
    def __init__(self, ref: FakeDocument, data: dict[str, Any] | None) -> None:
        self.reference = ref
        self.id = ref.id
        self.exists = data is not None
        self._data = data

    def to_dict(self) -> dict[str, Any] | None:
        return None if self._data is None else dict(self._data)

    def get(self, field: str) -> Any:
        return (self._data or {})[field]


def _apply(data: dict[str, dict[str, Any]], path: str, op: str, values: dict[str, Any]) -> None:
    if op == "create" and path in data:
        raise RuntimeError(f"document already exists: {path}")
    if op == "update" and path not in data:
        raise RuntimeError(f"no document to update: {path}")
    if op == "delete":
        data.pop(path, None)
        return
    doc = {} if op in ("create", "set") else dict(data.get(path, {}))
    for key, value in values.items():
        if isinstance(value, firestore.Increment):
            doc[key] = doc.get(key, 0) + value.value
        else:
            doc[key] = value
    data[path] = doc


class FakeDocument:
    def __init__(self, client: FakeClient, collection: str, doc_id: str) -> None:
        assert "/" not in doc_id
        self._client = client
        self.id = doc_id
        self.path = f"{collection}/{doc_id}"

    async def get(self, transaction: FakeTransaction | None = None) -> FakeSnapshot:
        if transaction is not None:
            assert not transaction.writes, "Firestore transactions require reads before writes"
        return FakeSnapshot(self, self._client.data.get(self.path))

    async def create(self, data: dict[str, Any]) -> None:
        _apply(self._client.data, self.path, "create", data)

    async def set(self, data: dict[str, Any], merge: bool = False) -> None:
        _apply(self._client.data, self.path, "merge" if merge else "set", data)

    async def update(self, data: dict[str, Any]) -> None:
        _apply(self._client.data, self.path, "update", data)


class FakeQuery:
    def __init__(self, client: FakeClient, name: str) -> None:
        self._client = client
        self._name = name
        self._filters: list[tuple[str, Any]] = []
        self._limit: int | None = None

    def where(self, *, filter: Any) -> FakeQuery:
        assert filter.op_string == "=="
        query = FakeQuery(self._client, self._name)
        query._filters = [*self._filters, (filter.field_path, filter.value)]
        return query

    def limit(self, count: int) -> FakeQuery:
        query = FakeQuery(self._client, self._name)
        query._filters, query._limit = self._filters, count
        return query

    async def stream(self) -> AsyncIterator[FakeSnapshot]:
        prefix = f"{self._name}/"
        matches = [
            FakeSnapshot(FakeDocument(self._client, self._name, path[len(prefix) :]), doc)
            for path, doc in list(self._client.data.items())
            if path.startswith(prefix) and all(doc.get(f) == v for f, v in self._filters)
        ]
        for snap in matches[: self._limit]:
            yield snap


class FakeCollection(FakeQuery):
    def document(self, doc_id: str) -> FakeDocument:
        return FakeDocument(self._client, self._name, doc_id)


class FakeBatch:
    def __init__(self, client: FakeClient) -> None:
        self._client = client
        self.writes: list[tuple[str, str, dict[str, Any]]] = []

    def set(self, ref: FakeDocument, data: dict[str, Any], merge: bool = False) -> None:
        self.writes.append((ref.path, "merge" if merge else "set", data))

    def update(self, ref: FakeDocument, data: dict[str, Any]) -> None:
        self.writes.append((ref.path, "update", data))

    def delete(self, ref: FakeDocument) -> None:
        self.writes.append((ref.path, "delete", {}))

    def _commit(self) -> None:
        staged = dict(self._client.data)
        for path, op, data in self.writes:
            _apply(staged, path, op, data)
        self._client.data = staged

    async def commit(self) -> None:
        async with self._client.lock:  # a write waits for transactions that hold read locks
            self._commit()


class FakeTransaction(FakeBatch):
    pass


class FakeClient:
    def __init__(self) -> None:
        self.data: dict[str, dict[str, Any]] = {}
        self.lock = asyncio.Lock()

    def collection(self, name: str) -> FakeCollection:
        return FakeCollection(self, name)

    def batch(self) -> FakeBatch:
        return FakeBatch(self)

    def transaction(self, max_attempts: int = 5) -> FakeTransaction:
        return FakeTransaction(self)

    def close(self) -> None:
        return None


def fake_async_transactional[T](
    fn: Callable[[Any], Awaitable[T]],
) -> Callable[[FakeTransaction], Awaitable[T]]:
    async def run(tx: FakeTransaction) -> T:
        async with tx._client.lock:
            result = await fn(tx)
            await asyncio.sleep(0)  # give racing tasks a chance to interleave before commit
            tx._commit()
            return result

    return run
