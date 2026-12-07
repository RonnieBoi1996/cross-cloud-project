# name: Ron
# reviewer: Roy

import hashlib
import hmac
import ipaddress
import logging
import os
import secrets
from datetime import date, datetime, timezone

from flask import (
    Flask,
    abort,
    flash,
    jsonify,
    redirect,
    render_template,
    request,
    session,
    url_for,
)
from pymongo.errors import PyMongoError

import metrics
import search_history
import services
import telemetry
import users
from weather_error import LocationNotFound, WeatherError

telemetry.init_logging()
# One line per search, for the business dashboard (see log_lookup).
lookup_log = logging.getLogger("weatherapp.lookups")

# Longer than any real place name or "lat,lon" pair. Anything longer is
# refused before it costs a WeatherAPI call.
MAX_QUERY_LENGTH = 100

app = Flask(__name__)
metrics.init_app(app)
telemetry.init_tracing(app)
# Signs the session cookie. Every gunicorn worker and every replica has to
# share it, so it comes from a Secret; the random fallback only exists so the
# image starts without one, and accounts are switched off in that case.
app.secret_key = os.getenv("SECRET_KEY") or secrets.token_hex(32)
app.config.update(
    SESSION_COOKIE_HTTPONLY=True,
    SESSION_COOKIE_SAMESITE="Lax",
    # TLS ends at the ALB, so the browser always talks https. Turn off only to
    # try logging in over plain http on a laptop.
    SESSION_COOKIE_SECURE=os.getenv("SESSION_COOKIE_SECURE", "true").lower() == "true",
)


def current_user():
    """The logged-in user from the session cookie, or None."""
    if "user_id" not in session:
        return None
    return {"id": session["user_id"], "username": session["username"]}


def csrf_token():
    """This session's CSRF token, created on first use; every form embeds it."""
    if "csrf" not in session:
        session["csrf"] = secrets.token_urlsafe(32)
    return session["csrf"]


def check_csrf():
    """Abort with 400 unless the submitted form carries this session's token."""
    supplied = request.form.get("csrf", "")
    expected = session.get("csrf", "")
    # An empty pair would otherwise compare equal.
    if not expected or not hmac.compare_digest(supplied, expected):
        abort(400)


@app.context_processor
def template_globals():
    return {
        "user": current_user(),
        "csrf_token": csrf_token,
        "accounts_enabled": users.enabled(),
    }


def client_ip():
    """The visitor's address, from the X-Forwarded-For the ALB adds.

    The right-most public address: the ALB appends the address it saw, and
    the hops after it (gateway, mesh) are private. Anything to the left was
    sent by the client and can be made up.
    """
    hops = [h.strip() for h in request.headers.get("X-Forwarded-For", "").split(",")]
    for hop in reversed(hops):
        try:
            addr = ipaddress.ip_address(hop)
        except ValueError:
            continue
        if addr.is_global:
            return hop
    return request.remote_addr or "unknown"


def visitor_id():
    """An anonymous, per-day visitor ID: a keyed hash of the address and date.

    Counting distinct IDs in Loki gives approximate unique visitors per day
    (one per address, so a household or an office counts once). The date is
    part of the hash, so the same visitor cannot be followed from one day to
    the next, and without the key the address cannot be recovered.
    """
    message = f"{date.today().isoformat()}|{client_ip()}".encode()
    return hmac.new(app.secret_key.encode(), message, hashlib.sha256).hexdigest()[:16]


def _logfmt(value):
    """Format one value for a logfmt line: quoted (with escapes) if it has
    spaces, quotes or "=", or is empty; bare otherwise."""
    text = str(value).replace("\\", "\\\\").replace('"', '\\"')
    return f'"{text}"' if not text or any(c in text for c in ' ="') else text


def log_lookup(event, **fields):
    """One logfmt line per visit or search, e.g.

    event=lookup outcome=success query=london location="London, United Kingdom" visitor=3f2a...

    The city lives here and not on a metric: Loki counts distinct values at
    query time (top cities, unique cities per day), where a metric label would
    store a new time series for every place anyone ever typed.
    """
    fields = {"event": event, **fields, "visitor": visitor_id()}
    lookup_log.info(" ".join(f"{k}={_logfmt(v)}" for k, v in fields.items()))


@app.route("/")
def index():
    query = request.args.get("q", "").strip()
    user = current_user()
    user_id = user["id"] if user else None
    forecast = None
    error = None
    if not query:
        log_lookup("visit")
    elif len(query) > MAX_QUERY_LENGTH:
        metrics.LOOKUPS.labels("forecast", "invalid").inc()
        log_lookup("lookup", outcome="invalid", query=query[:MAX_QUERY_LENGTH])
        error = "That location is too long. Try a city name."
        query = ""
    else:
        try:
            forecast = services.fetch_forecast(query)
            location = f"{forecast['name']}, {forecast['country']}"
            search_history.record(query, location, user_id)
            outcome = "success"
        except LocationNotFound:
            location = None
            error = "We couldn't find a place by that name."
            search_history.record(query, None, user_id)
            outcome = "not_found"
        except WeatherError as e:
            app.logger.warning("Forecast for %r failed: %s", query, e)
            location = None
            error = "Sorry, we couldn't get the forecast for that location."
            search_history.record(query, None, user_id)
            outcome = "upstream_error"
        metrics.LOOKUPS.labels("forecast", outcome).inc()
        log_lookup("lookup", outcome=outcome, query=query.lower(), location=location or "")

    history = search_history.for_user(user_id) if user else []
    return render_template(
        "index.html", query=query, forecast=forecast, error=error, history=history
    )


def _log_in(account):
    """Start a new session for account."""
    # A fresh session on every log-in, so a session id planted before it is
    # worthless afterwards.
    session.clear()
    session["user_id"] = account["id"]
    session["username"] = account["username"]


@app.route("/signup", methods=["GET", "POST"])
def signup():
    if request.method == "GET" or not users.enabled():
        return render_template("auth.html", mode="signup")

    check_csrf()
    username = request.form.get("username", "").strip()
    password = request.form.get("password", "")
    problem = users.validate(username, password)
    if problem is None and password != request.form.get("confirm", ""):
        problem = "The two passwords do not match."
    if problem:
        flash(problem, "warning")
        return render_template("auth.html", mode="signup", username=username), 400

    try:
        account = users.create(username, password)
    except users.UsernameTaken:
        flash("That username is taken.", "warning")
        return render_template("auth.html", mode="signup", username=username), 409
    except users.Unavailable:
        app.logger.exception("sign-up failed: user database unavailable")
        flash("Accounts are unavailable right now. Please try again later.", "danger")
        return render_template("auth.html", mode="signup", username=username), 503

    _log_in(account)
    flash(f"Welcome, {account['username']}!", "success")
    return redirect(url_for("index"))


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "GET" or not users.enabled():
        return render_template("auth.html", mode="login")

    check_csrf()
    username = request.form.get("username", "").strip()
    password = request.form.get("password", "")
    try:
        account = users.authenticate(username, password)
    except users.Unavailable:
        app.logger.exception("log-in failed: user database unavailable")
        flash("Accounts are unavailable right now. Please try again later.", "danger")
        return render_template("auth.html", mode="login", username=username), 503

    if account is None:
        flash("Wrong username or password.", "warning")
        return render_template("auth.html", mode="login", username=username), 401

    _log_in(account)
    return redirect(url_for("index"))


@app.route("/logout", methods=["POST"])
def logout():
    check_csrf()
    session.clear()
    return redirect(url_for("index"))


@app.route("/api/autocomplete")
def autocomplete():
    """Autocomplete functionality"""
    # Counted, not logged: the browser calls this on every pause in typing, so
    # a log line each time would be most of the log volume and tell little.
    query = request.args.get("q", "").strip()
    if len(query) < 2 or len(query) > MAX_QUERY_LENGTH:
        metrics.LOOKUPS.labels("autocomplete", "invalid").inc()
        return jsonify([])
    try:
        results = services.search_locations(query)
    except WeatherError as e:
        app.logger.warning("Location search failed: %s", e)
        metrics.LOOKUPS.labels("autocomplete", "upstream_error").inc()
        return jsonify([])
    metrics.LOOKUPS.labels("autocomplete", "success" if results else "not_found").inc()
    return jsonify(results)


@app.route("/health")
def health():
    """Probe target for Kubernetes, the ALB and the Jenkins smoke test.

    Deliberately does not check the databases: a MySQL restart should not get
    every app pod killed by its liveness probe, and the app degrades without
    them rather than failing.
    """
    return jsonify(status="ok")


@app.route("/internal/search-log")
def search_log_export():
    """Searches from the last 24 hours, for n8n to fetch. Staging only."""
    # 404 rather than 403 when off, so production does not reveal that the
    # endpoint exists at all.
    if not search_history.log_enabled():
        abort(404)
    if not search_history.authorized(request.headers.get("Authorization")):
        return jsonify(error="unauthorized"), 401, {"WWW-Authenticate": "Bearer"}

    try:
        searches = search_history.recent()
    except PyMongoError:
        app.logger.exception("search log export failed: MongoDB unavailable")
        return jsonify(error="search history unavailable"), 503

    return jsonify(
        environment=search_history.ENVIRONMENT,
        generated_at=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        window_hours=int(search_history.WINDOW.total_seconds() // 3600),
        count=len(searches),
        searches=searches,
    )


if __name__ == "__main__":
    app.run(debug=True)
