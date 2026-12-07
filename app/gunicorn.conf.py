# name: Ron

"""gunicorn settings, and the hooks that keep the metrics right across workers.

Read by `gunicorn -c gunicorn.conf.py` (the Dockerfile's CMD). The hooks run in
two kinds of process: on_starting, when_ready and child_exit in the master;
post_fork and worker_abort in a worker.
"""

import os
import shutil

bind = "0.0.0.0:8000"
workers = int(os.getenv("GUNICORN_WORKERS", "3"))
# Longer than the 10 s WeatherAPI timeout, so a slow upstream fails the request
# rather than getting the worker killed.
timeout = 30
# Off on purpose (see telemetry.py): the app must be imported after the fork.
preload_app = False

# Where the master serves the summed metrics of every worker. Not the app port:
# the edge gateway routes the app port to the internet, and this one is never
# routed anywhere, so /metrics cannot be reached from outside the cluster.
METRICS_PORT = int(os.getenv("METRICS_PORT", "9100"))
MULTIPROC_DIR = os.getenv("PROMETHEUS_MULTIPROC_DIR", "")


def on_starting(server):
    """Master, once, before anything else: start with an empty metrics dir."""
    # Files left by a previous run would be summed into this one's counters.
    if MULTIPROC_DIR:
        shutil.rmtree(MULTIPROC_DIR, ignore_errors=True)
        os.makedirs(MULTIPROC_DIR, exist_ok=True)


def when_ready(server):
    """Master, once the server socket is open: serve /metrics on METRICS_PORT.

    The registry reads every worker's files in PROMETHEUS_MULTIPROC_DIR on
    each scrape and returns the sum, so one scrape covers the whole pod.
    """
    if not MULTIPROC_DIR:
        return
    from prometheus_client import CollectorRegistry, multiprocess, start_http_server

    registry = CollectorRegistry()
    multiprocess.MultiProcessCollector(registry)
    start_http_server(METRICS_PORT, registry=registry)
    server.log.info("metrics on :%d/metrics", METRICS_PORT)


def post_fork(server, worker):
    """Worker, right after it is forked: count itself as live (gauge = 1)."""
    import metrics

    metrics.WORKERS.set(1)


def child_exit(server, worker):
    """Master, when a worker has exited: forget its live gauges, count the exit."""
    if not MULTIPROC_DIR:
        return
    from prometheus_client import multiprocess

    import metrics

    # Drops the dead worker's gauges from the live sums.
    multiprocess.mark_process_dead(worker.pid)
    metrics.WORKER_EXITS.inc()


def worker_abort(worker):
    """Worker, when the master kills it for exceeding the timeout (SIGABRT)."""
    import metrics

    metrics.WORKER_TIMEOUTS.inc()
