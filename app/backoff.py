# name: Ron

"""Stop calling a backing service for a while after it fails.

The cache and the search history are optional: the forecast must work without
them. Without this, every request during an outage would wait out a connection
timeout before carrying on, and log a traceback that Vector forwards to
Discord. With it, the first failure is logged once and the service is skipped
until the cool-down ends.
"""

import logging
import time


class Backoff:
    def __init__(self, name, cooldown_seconds=30):
        self._logger = logging.getLogger(f"weatherapp.{name}")
        self._name = name
        self._cooldown = cooldown_seconds
        self._until = 0.0

    def available(self):
        return time.monotonic() >= self._until

    def failed(self, exc):
        # Only the failure that opens the window is logged; the requests that
        # skip the service during it are silent.
        if self.available():
            self._logger.error(
                "%s unavailable, skipping it for %ss: %s", self._name, self._cooldown, exc
            )
        self._until = time.monotonic() + self._cooldown
