# Name: Ron
# Reviewer: Tomer

# Python 3.13 (D3.12): 3.10 reached end of life in October 2026 and its image
# no longer gets Debian security updates. Pinned by digest, so every build
# starts from exactly the same base; bump the digest to pick up new patches.
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

WORKDIR /app

# copy requirements first so this layer is cached
# and only reinstalls when requirements.txt actually changes
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# now copy the rest
COPY . .

# create a non-root user and make him the owner of /app
RUN useradd --create-home --uid 1000 appuser \
    && chown -R appuser:appuser /app
USER appuser

# Each gunicorn worker writes its metrics here and the master serves the sum
# (gunicorn.conf.py). Emptied on every start.
ENV PROMETHEUS_MULTIPROC_DIR=/tmp/prometheus-multiproc

# the port gunicorn listens on, and the metrics port (never routed publicly)
EXPOSE 8000 9100

# Bind address, worker count and the metrics hooks are all in gunicorn.conf.py.
# wsgi:app  ->  the `app` object living inside wsgi.py
CMD ["gunicorn", "-c", "gunicorn.conf.py", "wsgi:app"]