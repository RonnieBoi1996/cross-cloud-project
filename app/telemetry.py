# name: Ron

"""Traces, sent to Alloy over OTLP, and trace IDs on every log line.

Off unless OTEL_EXPORTER_OTLP_ENDPOINT is set, so the image still runs on its
own: the Jenkins smoke test starts it with nothing to send traces to. Every
other setting comes from the standard OTEL_* variables the chart sets:
OTEL_SERVICE_NAME, OTEL_RESOURCE_ATTRIBUTES (the environment),
OTEL_TRACES_SAMPLER and its argument.

Called from app.py at import time. gunicorn imports the app in each worker
after forking (preload_app is off), so the exporter's background thread
starts in the worker that uses it. Turning preload_app on would start it in the
master instead, and the workers would silently send nothing.

The WeatherAPI call is traced by hand in services.py rather than through the
requests instrumentation: that would record the full URL, and the URL carries
the API key.
"""

import logging
import os

from opentelemetry import trace


def enabled():
    """Tracing is on only when the chart sets an OTLP endpoint."""
    return bool(os.getenv("OTEL_EXPORTER_OTLP_ENDPOINT"))


class _TraceIdFilter(logging.Filter):
    """Appends trace_id=<id> to lines logged while a request is being traced.

    Grafana turns that into a link from the log line to the trace in Tempo.
    Outside a trace (start-up, background threads) nothing is appended.
    """

    def filter(self, record):
        """Add trace_suffix to every record; never drops one (returns True)."""
        ctx = trace.get_current_span().get_span_context()
        record.trace_suffix = f" trace_id={ctx.trace_id:032x}" if ctx.is_valid else ""
        return True


def init_logging(level=logging.INFO):
    """Configure the root logger: level, format, and the trace ID filter.

    Format: "LEVEL logger: message[ trace_id=...]". alloy-node reads the level
    from the start of the line and the trace ID from the end, so keep both
    where they are if the format changes.
    """
    # gunicorn does not configure the root logger, so without this the app's
    # own INFO lines would never reach stdout, where the cluster collects them.
    logging.basicConfig(
        level=level, format="%(levelname)s %(name)s: %(message)s%(trace_suffix)s"
    )
    for handler in logging.getLogger().handlers:
        handler.addFilter(_TraceIdFilter())


def init_tracing(app):
    """Start exporting spans and instrument Flask, Redis, PyMySQL and PyMongo.

    A no-op without OTEL_EXPORTER_OTLP_ENDPOINT. Imports are inside so the
    OpenTelemetry SDK is only loaded when tracing is on.
    """
    if not enabled():
        return

    from opentelemetry.exporter.otlp.proto.http.trace_exporter import OTLPSpanExporter
    from opentelemetry.instrumentation.flask import FlaskInstrumentor
    from opentelemetry.instrumentation.pymongo import PymongoInstrumentor
    from opentelemetry.instrumentation.pymysql import PyMySQLInstrumentor
    from opentelemetry.instrumentation.redis import RedisInstrumentor
    from opentelemetry.sdk.resources import Resource
    from opentelemetry.sdk.trace import TracerProvider
    from opentelemetry.sdk.trace.export import BatchSpanProcessor

    # Resource.create() and TracerProvider() read the OTEL_* variables
    # themselves: service name, environment, sampler.
    provider = TracerProvider(resource=Resource.create())
    provider.add_span_processor(BatchSpanProcessor(OTLPSpanExporter()))
    trace.set_tracer_provider(provider)

    # Probes hit /health every few seconds; tracing them would be most of the
    # traces and none of the interest.
    FlaskInstrumentor().instrument_app(app, excluded_urls="/health")
    # Redis command arguments are recorded as "?", PyMySQL records the SQL
    # with placeholders and PyMongo leaves the query out unless asked, so no
    # cached payload, password hash or search term ends up in a span.
    RedisInstrumentor().instrument()
    PyMySQLInstrumentor().instrument()
    PymongoInstrumentor().instrument()
