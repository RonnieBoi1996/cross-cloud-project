# name: Ron

"""Redis cache in front of WeatherAPI.

Off unless REDIS_URL is set, so the image still runs on its own (the Jenkins
smoke test starts it with no backing services at all). When Redis is down the
call goes straight to WeatherAPI: a cache miss, never an error.

Every key starts with REDIS_KEY_PREFIX, the namespace. Staging and production
share one Redis, and each environment's Redis user may only touch keys under
its own prefix.
"""

import hashlib
import json
import os

import redis

import metrics
from backoff import Backoff

REDIS_URL = os.getenv("REDIS_URL", "")
PREFIX = os.getenv("REDIS_KEY_PREFIX", "local")

_backoff = Backoff("cache")
_client = None


def _redis():
    """The Redis client, created on first use and reused by the worker."""
    global _client
    if _client is None:
        # Short timeouts: a slow cache must cost less than the API call it saves.
        _client = redis.Redis.from_url(
            REDIS_URL, socket_connect_timeout=0.5, socket_timeout=0.5
        )
    return _client


def key(endpoint, params):
    """Same endpoint and parameters, same key. The API key is never part of it."""
    normalized = {k: str(v).strip().lower() for k, v in params.items() if k != "key"}
    digest = hashlib.sha256(json.dumps(normalized, sort_keys=True).encode()).hexdigest()
    return f"{PREFIX}:weatherapi:{endpoint}:{digest}"


def get(cache_key, endpoint):
    """The cached value, or None on a miss or when Redis is unavailable.

    endpoint only labels the hit/miss counter (forecast, search).
    """
    if not REDIS_URL:
        metrics.CACHE.labels(endpoint, "disabled").inc()
        return None
    if not _backoff.available():
        metrics.CACHE.labels(endpoint, "unavailable").inc()
        return None
    try:
        raw = _redis().get(cache_key)
    except redis.RedisError as exc:
        _backoff.failed(exc)
        metrics.CACHE.labels(endpoint, "unavailable").inc()
        return None
    metrics.CACHE.labels(endpoint, "miss" if raw is None else "hit").inc()
    return json.loads(raw) if raw is not None else None


def put(cache_key, value, ttl_seconds):
    """Store value under cache_key for ttl_seconds; skipped when Redis is off or down."""
    if not REDIS_URL or not _backoff.available():
        return
    try:
        _redis().set(cache_key, json.dumps(value), ex=ttl_seconds)
    except redis.RedisError as exc:
        _backoff.failed(exc)
