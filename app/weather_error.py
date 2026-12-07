# name: Ron
# reviewer: Roy

class WeatherError(Exception):
    """Raised when a WeatherAPI request fails"""


class LocationNotFound(WeatherError):
    """WeatherAPI answered, but knows no place matching the query.

    The user's input, not an outage: counted apart from real failures so a
    run of typos never looks like WeatherAPI being down.
    """
