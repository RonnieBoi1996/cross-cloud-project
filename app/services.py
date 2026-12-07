# name: Ron
# reviewer: Roy

import logging
import os
import time
from datetime import datetime
import requests
from opentelemetry import trace
from opentelemetry.trace import SpanKind, StatusCode
import cache
import metrics
from weather_error import LocationNotFound, WeatherError

log = logging.getLogger(__name__)
tracer = trace.get_tracer(__name__)

API_KEY = os.getenv("WEATHER_API_KEY")
BASE_URL = "https://api.weatherapi.com/v1"

# The app still starts without it (the health check passes), but every
# forecast and search fails, so say so once, loudly.
if not API_KEY:
    log.error("WEATHER_API_KEY is not set: every forecast and search will fail")
DAYS = 7

# How long a WeatherAPI answer is served from Redis. Forecasts change through
# the day; the list of places matching "lond" does not.
CACHE_TTL = {
    "forecast.json": int(os.getenv("CACHE_TTL_FORECAST", "600")),
    "search.json": int(os.getenv("CACHE_TTL_SEARCH", "86400")),
}


# WeatherAPI's own error codes (the "error.code" in a 4xx body), named for the
# error label on weatherapp_upstream_requests_total. A fixed list, so the label
# cannot grow; anything else is "other".
_API_ERRORS = {
    1002: "invalid_key",  # key not provided
    1003: "invalid_input",  # q not provided
    1005: "invalid_input",  # request URL invalid
    1006: "location_not_found",
    2006: "invalid_key",
    2007: "quota_exceeded",  # monthly calls used up
    2008: "key_disabled",
    2009: "no_access",  # endpoint not in the plan
    9000: "invalid_input",
    9001: "invalid_input",  # too many locations in one request
    9999: "upstream_internal",
}


def _api_error(response):
    """Name a failed response for the metrics."""
    if response.status_code == 429:
        return "rate_limited"
    try:
        code = response.json()["error"]["code"]
    except (ValueError, KeyError, TypeError):
        return "upstream_internal" if response.status_code >= 500 else "other"
    return _API_ERRORS.get(code, "other")


def __get(endpoint, params):
    """Call a WeatherAPI endpoint and return the parsed JSON, through the cache."""
    name = endpoint.removesuffix(".json")  # the metrics' endpoint label
    cache_key = cache.key(endpoint, params)
    cached = cache.get(cache_key, name)
    if cached is not None:
        return cached

    params["key"] = API_KEY
    code, error = "none", "none"
    start = time.perf_counter()
    # Traced by hand: the requests instrumentation would put the full URL,
    # API key included, into the span. Status is set below rather than from
    # the exception, so "no such place" does not count as a failed call.
    with tracer.start_as_current_span(
        f"GET weatherapi {name}",
        kind=SpanKind.CLIENT,
        record_exception=False,
        set_status_on_exception=False,
        attributes={
            "http.request.method": "GET",
            "server.address": "api.weatherapi.com",
            "url.path": f"/v1/{endpoint}",
        },
    ) as span:
        try:
            response = requests.get(f"{BASE_URL}/{endpoint}", params=params, timeout=10)
            code = str(response.status_code)
            span.set_attribute("http.response.status_code", response.status_code)
            response.raise_for_status()  # Raise exception in case of 4xx/5xx
            data = response.json()
        # Never the exception's own text: requests puts the full URL in it, and
        # the URL carries the API key. These messages end up in Loki and in
        # alerts. "from None" keeps the original exception out of any traceback.
        except requests.HTTPError as e:
            error = _api_error(e.response)
            if error == "location_not_found":
                raise LocationNotFound(f"{endpoint}: no matching location") from None
            span.set_status(StatusCode.ERROR, error)
            raise WeatherError(f"{endpoint}: HTTP {e.response.status_code} ({error})") from None
        except requests.RequestException as e:
            # A response that arrived but was not JSON keeps its status code.
            if code != "none":
                error = "invalid_response"
            elif isinstance(e, requests.Timeout):
                error = "timeout"
            elif isinstance(e, requests.ConnectionError):
                error = "connection_error"
            else:
                error = "other"
            span.set_status(StatusCode.ERROR, error)
            raise WeatherError(f"{endpoint}: {type(e).__name__}") from None
        finally:
            metrics.UPSTREAM_LATENCY.labels(name).observe(time.perf_counter() - start)
            metrics.UPSTREAM_REQUESTS.labels(name, code, error).inc()

    # Only successes are cached, so a WeatherAPI outage is not remembered.
    cache.put(cache_key, data, CACHE_TTL.get(endpoint, 600))
    return data


def search_locations(query):
    """Return matching locations for the autocomplete dropdown."""
    query = query.strip()
    if len(query) < 2:  # WeatherAPI's search needs at least 2 chars
        return []

    # Extract only the data required for the dropdown
    return [
        {
            "name": item["name"],
            "region": item.get("region", ""),
            "country": item.get("country", ""),
            "lat": item["lat"],
            "lon": item["lon"],
        }
        for item in __get("search.json", {"q": query})
    ]


def fetch_forecast(query):
    """Return a simplified 7-day forecast for the given location."""
    data = __get("forecast.json", {"q": query, "days": DAYS, "aqi": "no", "alerts": "no"})

    # Extract forecast info into a list of dicts, each dict is a day
    days = []
    for entry in data["forecast"]["forecastday"]:
        day = entry["day"]
        days.append({
            "date": entry["date"],
            "weekday": datetime.strptime(entry["date"], "%Y-%m-%d").strftime("%A"),  # e.g. "Monday"
            "min_c": day["mintemp_c"],
            "max_c": day["maxtemp_c"],
            "condition": day["condition"]["text"],
            "chance_of_rain": day["daily_chance_of_rain"]
        })


    return {
        "name": data["location"]["name"],
        "country": data["location"]["country"],
        "current": {
            "temp_c": data["current"]["temp_c"],
            "condition": data["current"]["condition"]["text"]
        },
        "days": days,
    }