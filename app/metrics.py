# name: Ron

"""Prometheus metrics, safe under gunicorn's pre-fork workers.

Each gunicorn worker is its own process with its own copy of every counter.
With PROMETHEUS_MULTIPROC_DIR set (the image sets it), prometheus_client keeps
the values in per-process files there instead, and the master process serves
the sum of all of them on METRICS_PORT (gunicorn.conf.py). A scrape therefore
sees the whole pod, not whichever worker happened to answer.

Every label below has a small, fixed set of values. Nothing a user types (a
city, a username, a raw URL) is ever a label: each distinct value would be a
new time series, stored for months. Cities go to the logs instead (app.py),
where Loki can count them without that cost.

Environment (staging/production) is not a label here either. Alloy adds it
from the pod's namespace at scrape time, so it cannot be set wrong.
"""

import time

from flask import g, request
from prometheus_client import Counter, Gauge, Histogram

# ---------------------------------------------------------------------------
# HTTP (RED)
# ---------------------------------------------------------------------------

REQUESTS = Counter(
    "weatherapp_http_requests_total",
    "HTTP requests answered, by route and status code.",
    ["method", "endpoint", "status"],
)

# Buckets from 5 ms to 10 s. Each bucket is one more series per route, so the
# list is short, and dense around 100-500 ms, where the latency SLO sits.
LATENCY = Histogram(
    "weatherapp_http_request_duration_seconds",
    "Time from request received to response returned, in seconds.",
    ["method", "endpoint"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0),
)

# gunicorn's sync workers handle one request each, so requests in progress is
# also the number of busy workers. livesum: add up the live workers' values,
# and forget a worker's value once it exits.
IN_PROGRESS = Gauge(
    "weatherapp_http_requests_in_progress",
    "Requests being handled right now, which is also the number of busy workers.",
    multiprocess_mode="livesum",
)

# ---------------------------------------------------------------------------
# gunicorn (set from the hooks in gunicorn.conf.py)
# ---------------------------------------------------------------------------

WORKERS = Gauge(
    "weatherapp_gunicorn_workers",
    "Live gunicorn workers. Each worker sets 1, so the live sum is the count.",
    multiprocess_mode="livesum",
)

WORKER_EXITS = Counter(
    "weatherapp_gunicorn_worker_exits_total",
    "Workers that exited and were replaced by the master: crashes, timeouts, OOM.",
)

WORKER_TIMEOUTS = Counter(
    "weatherapp_gunicorn_worker_timeouts_total",
    "Workers killed for taking longer than gunicorn's timeout on one request.",
)

# ---------------------------------------------------------------------------
# Business
# ---------------------------------------------------------------------------

# endpoint: forecast (a search on the home page) or autocomplete (the
# dropdown, one call per keystroke pause).
# outcome:  success, not_found (WeatherAPI knows no such place), invalid (the
#           input was rejected before calling WeatherAPI) or upstream_error.
LOOKUPS = Counter(
    "weatherapp_lookups_total",
    "Weather lookups, by kind and outcome.",
    ["endpoint", "outcome"],
)

# ---------------------------------------------------------------------------
# WeatherAPI, the upstream dependency
# ---------------------------------------------------------------------------

# code:  the HTTP status, or "none" when no response arrived at all.
# error: "none" on success, otherwise one of the names in services._API_ERRORS,
#        or timeout, connection_error, invalid_response, other.
UPSTREAM_REQUESTS = Counter(
    "weatherapp_upstream_requests_total",
    "Calls to WeatherAPI that missed the cache, by endpoint, HTTP status and error.",
    ["endpoint", "code", "error"],
)

UPSTREAM_LATENCY = Histogram(
    "weatherapp_upstream_request_duration_seconds",
    "WeatherAPI response time, in seconds. The client gives up at 10 s.",
    ["endpoint"],
    buckets=(0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0),
)

# result: hit, miss, unavailable (Redis down or in its back-off window) or
#         disabled (no REDIS_URL, e.g. the Jenkins smoke test).
CACHE = Counter(
    "weatherapp_cache_requests_total",
    "Redis cache lookups in front of WeatherAPI, by endpoint and result.",
    ["endpoint", "result"],
)


def init_app(app):
    """Time and count every request the app answers."""

    @app.before_request
    def _start_timer():
        g._metrics_start = time.perf_counter()
        IN_PROGRESS.inc()

    @app.after_request
    def _record(response):
        start = g.pop("_metrics_start", None)
        if start is not None:
            # The route pattern ("/api/autocomplete"), never the raw path:
            # every random URL a scanner tries would otherwise be a series.
            endpoint = request.url_rule.rule if request.url_rule else "unmatched"
            LATENCY.labels(request.method, endpoint).observe(time.perf_counter() - start)
            REQUESTS.labels(request.method, endpoint, str(response.status_code)).inc()
        return response

    # after_request is skipped if a hook before it raised; teardown always runs,
    # so the gauge cannot drift upwards.
    @app.teardown_request
    def _done(_exc):
        IN_PROGRESS.dec()
