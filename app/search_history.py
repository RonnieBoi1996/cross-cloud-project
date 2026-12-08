# name: Ron

"""Every search, stored in MongoDB.

Two readers:

* a logged-in user sees their own recent searches on the home page;
* n8n reads the last 24 hours from /internal/search-log. That endpoint is
  staging only: it answers 404 unless SEARCH_LOG_ENABLED is "true", which the
  Helm chart sets only in the staging namespace, and a bearer token exists.

Recording is off unless MONGO_URI is set, so the image still runs on its own.
When MongoDB is down the search is not recorded, and the user still gets their
forecast.

Documents expire on their own after HISTORY_DAYS through a TTL index.
"""

import hmac
import json
import logging
import os
from datetime import datetime, timedelta, timezone

import pymongo
from pymongo.errors import PyMongoError

from backoff import Backoff

WINDOW = timedelta(hours=24)
HISTORY_DAYS = int(os.getenv("SEARCH_HISTORY_DAYS", "30"))

ENVIRONMENT = os.getenv("APP_ENV", "unknown")
MONGO_URI = os.getenv("MONGO_URI", "")
LOG_ENABLED = os.getenv("SEARCH_LOG_ENABLED", "false").lower() == "true"
TOKEN = os.getenv("SEARCH_LOG_TOKEN", "")

logger = logging.getLogger("weatherapp.search")
_backoff = Backoff("search history")
_collection = None
_indexes_ready = False


def recording():
    return bool(MONGO_URI)


def log_enabled():
    """True only when the staging endpoint is switched on and a token exists to
    protect the reads."""
    return LOG_ENABLED and bool(TOKEN) and recording()


def _searches():
    global _collection, _indexes_ready
    if _collection is None:
        # The database is the one named in the URI: one per environment.
        client = pymongo.MongoClient(
            MONGO_URI, serverSelectionTimeoutMS=2000, connectTimeoutMS=2000, tz_aware=True
        )
        _collection = client.get_default_database()["searches"]
    if not _indexes_ready:
        # Idempotent, so every worker running it on its first search is fine.
        _collection.create_index("ts", expireAfterSeconds=HISTORY_DAYS * 86400)
        _collection.create_index([("user_id", pymongo.ASCENDING), ("ts", pymongo.DESCENDING)])
        _indexes_ready = True
    return _collection


def _now():
    return datetime.now(timezone.utc)


def _iso(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def record(query, location=None, user_id=None):
    """Log one search. location is "City, Country" when the forecast resolved,
    None when the lookup failed. user_id is None for anonymous searches."""
    if not recording():
        return

    # json.dumps quotes the user's text, so a newline in it cannot forge a
    # second log line.
    logger.info("search query=%s location=%s", json.dumps(query), json.dumps(location))

    if not _backoff.available():
        return
    try:
        _searches().insert_one(
            {
                "ts": _now(),
                "query": query,
                "location": location,
                "ok": location is not None,
                "user_id": user_id,
            }
        )
    except PyMongoError as exc:
        # Losing a history entry must never break a user's search.
        _backoff.failed(exc)


def for_user(user_id, limit=10):
    """The user's most recent successful searches, one per location, newest
    first. Empty when MongoDB is unavailable."""
    if not recording() or not _backoff.available():
        return []
    try:
        rows = _searches().aggregate(
            [
                {"$match": {"user_id": user_id, "ok": True}},
                {"$sort": {"ts": -1}},
                {"$group": {"_id": "$location", "query": {"$first": "$query"}, "ts": {"$first": "$ts"}}},
                {"$sort": {"ts": -1}},
                {"$limit": limit},
            ]
        )
        return [{"location": r["_id"], "query": r["query"], "time": _iso(r["ts"])} for r in rows]
    except PyMongoError as exc:
        _backoff.failed(exc)
        return []


def recent():
    """Every search from the last 24 hours, oldest first. Raises when MongoDB
    is unavailable: n8n should see a failure, not an empty log."""
    rows = _searches().find(
        {"ts": {"$gte": _now() - WINDOW}},
        {"_id": 0, "ts": 1, "query": 1, "location": 1, "ok": 1},
    ).sort("ts", pymongo.ASCENDING)
    return [
        {"time": _iso(r["ts"]), "query": r["query"], "location": r["location"], "ok": r["ok"]}
        for r in rows
    ]


def authorized(header):
    """Check an "Authorization: Bearer <token>" header in constant time."""
    scheme, _, supplied = (header or "").partition(" ")
    if scheme != "Bearer" or not supplied:
        return False
    return hmac.compare_digest(supplied.encode(), TOKEN.encode())
