# name: Ron

"""User accounts, stored in MySQL.

Off unless MYSQL_HOST and SECRET_KEY are both set: without a database there is
nowhere to keep accounts, and without a stable secret key a session signed by
one gunicorn worker would be rejected by the next. When off, the sign-up and
log-in pages say so and the rest of the app works as before.

Passwords are stored as werkzeug hashes (scrypt), never in plain text.
"""

import os
import re

import pymysql
from werkzeug.security import check_password_hash, generate_password_hash

HOST = os.getenv("MYSQL_HOST", "")
PORT = int(os.getenv("MYSQL_PORT", "3306"))
DATABASE = os.getenv("MYSQL_DATABASE", "weatherapp")
USER = os.getenv("MYSQL_USER", "weatherapp")
PASSWORD = os.getenv("MYSQL_PASSWORD", "")

USERNAME_RE = re.compile(r"^[A-Za-z0-9_.-]{3,32}$")
PASSWORD_MIN, PASSWORD_MAX = 8, 128

# Checked against when the username does not exist, so a failed log-in takes
# as long either way and does not reveal which usernames are taken.
_DUMMY_HASH = generate_password_hash("not-a-real-password")

_schema_ready = False


class UsernameTaken(Exception):
    pass


class Unavailable(Exception):
    """The database could not be reached."""


def enabled():
    return bool(HOST) and bool(os.getenv("SECRET_KEY"))


def _connect():
    try:
        return pymysql.connect(
            host=HOST,
            port=PORT,
            user=USER,
            password=PASSWORD,
            database=DATABASE,
            charset="utf8mb4",
            cursorclass=pymysql.cursors.DictCursor,
            # Fail fast: someone is waiting on the log-in page.
            connect_timeout=3,
            read_timeout=5,
            write_timeout=5,
            autocommit=True,
        )
    except pymysql.MySQLError as exc:
        raise Unavailable(str(exc)) from exc


def _ensure_schema(conn):
    """Create the table on first use rather than at import, so the app starts
    even when MySQL is still coming up. Safe for all workers to race on.

    The default utf8mb4 collation is case-insensitive, so "Ron" and "ron" are
    the same username as far as the unique key is concerned.
    """
    global _schema_ready
    if _schema_ready:
        return
    with conn.cursor() as cur:
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS users (
                id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
                username      VARCHAR(32)  NOT NULL,
                password_hash VARCHAR(255) NOT NULL,
                created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
                last_login_at DATETIME     NULL,
                UNIQUE KEY users_username (username)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            """
        )
    _schema_ready = True


def validate(username, password):
    """A message describing what is wrong with the sign-up form, or None."""
    if not USERNAME_RE.match(username):
        return "Usernames are 3 to 32 characters: letters, digits, dot, dash or underscore."
    if not PASSWORD_MIN <= len(password) <= PASSWORD_MAX:
        return f"Passwords are {PASSWORD_MIN} to {PASSWORD_MAX} characters."
    return None


def create(username, password):
    """Create an account and return {"id", "username"}."""
    password_hash = generate_password_hash(password)
    conn = _connect()
    try:
        _ensure_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO users (username, password_hash) VALUES (%s, %s)",
                (username, password_hash),
            )
            return {"id": cur.lastrowid, "username": username}
    except pymysql.err.IntegrityError as exc:
        raise UsernameTaken(username) from exc
    except pymysql.MySQLError as exc:
        raise Unavailable(str(exc)) from exc
    finally:
        conn.close()


def authenticate(username, password):
    """{"id", "username"} when the credentials match, otherwise None."""
    conn = _connect()
    try:
        _ensure_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                "SELECT id, username, password_hash FROM users WHERE username = %s",
                (username,),
            )
            row = cur.fetchone()
            if row is None:
                check_password_hash(_DUMMY_HASH, password)
                return None
            if not check_password_hash(row["password_hash"], password):
                return None
            cur.execute("UPDATE users SET last_login_at = UTC_TIMESTAMP() WHERE id = %s", (row["id"],))
            return {"id": row["id"], "username": row["username"]}
    except pymysql.MySQLError as exc:
        raise Unavailable(str(exc)) from exc
    finally:
        conn.close()
