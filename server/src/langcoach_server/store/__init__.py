from __future__ import annotations

from ..config import Settings
from .base import Store
from .sqlite import SQLiteStore

__all__ = ["SQLiteStore", "Store", "build_store"]


def build_store(settings: Settings) -> Store:
    if settings.store == "firestore":
        from .firestore import FirestoreStore  # optional dependency (extra: gcp)

        return FirestoreStore(
            project=settings.firestore_project, database=settings.firestore_database
        )
    return SQLiteStore(settings.sqlite_path)
