#!/usr/bin/env python3
"""Keystat leaderboard service.

Stores what people who opted in chose to share: a handle and, per day and mode, a few typing
aggregates. There is no manager or admin role, no endpoint returns another person's daily rows,
and no email is ever asked for or stored.

    python3 server/keystat_boards.py --db boards.sqlite --port 8787
    python3 server/keystat_boards.py --db mongodb+srv://... --port 8787

The boards live in a SQLite file (Python standard library only) or, when the address starts with
`mongodb`, in MongoDB (needs `pymongo`). `server/api/index.py` runs the same service on Vercel.
The service speaks plain HTTP; in front of the internet it belongs behind something that
terminates TLS.

Only the global board can be read without signing in, at `/v1/public/global`: handles and
figures, as the web page shows them. Every other board is for its members alone.
"""

import argparse
import datetime
import hashlib
import hmac
import json
import math
import re
import secrets
import os
import sqlite3
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

NOTICE = "Boards are for fun, not prizes."
MODES = ("prose", "coding", "terminal", "chat", "prompting", "browser", "other")
METRICS = ("speed", "accuracy", "consistency")
GLOBAL_BOARD = "global"

MAX_BODY_BYTES = 8 * 1024
MAX_CLOCK_SKEW_SECONDS = 300
# Active minutes a member needs in the week (or in all time, for the all-time view) to be ranked.
MIN_ACTIVE_MINUTES = 120
# A board answer lists at most this many rows; the caller's own figure is always in `you`.
MAX_ROWS = 100
# A day is unranked above this net speed, or when the rhythm figure (the coefficient of variation
# of the gaps between keys) is this even over a long stretch, as a macro's is.
MAX_PLAUSIBLE_NET_WPM = 220
MIN_HUMAN_RHYTHM = 0.05
RHYTHM_CHECK_MINUTES = 30

HANDLE = re.compile(r"[A-Za-z0-9_-]{3,24}")
DAY = re.compile(r"\d{4}-\d{2}-\d{2}")
WEEK = re.compile(r"(\d{4})-W(\d{2})")
# Letters that are hard to tell apart (0/o, 1/l/i) are left out of board codes.
CODE_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"
CODE_LENGTH = 8
MODE_KEYS = {"net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS installs(
    id TEXT PRIMARY KEY, handle TEXT NOT NULL, handle_key TEXT NOT NULL UNIQUE,
    secret TEXT NOT NULL, hidden INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS boards(code TEXT PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS memberships(
    board TEXT NOT NULL, install TEXT NOT NULL, PRIMARY KEY(board, install)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS days(
    install TEXT NOT NULL, day TEXT NOT NULL, goal_met INTEGER NOT NULL,
    unranked INTEGER NOT NULL, reason TEXT,
    PRIMARY KEY(install, day)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS day_modes(
    install TEXT NOT NULL, day TEXT NOT NULL, mode TEXT NOT NULL,
    net_wpm REAL, accuracy REAL, active_minutes REAL NOT NULL, clean_words INTEGER NOT NULL,
    median_burst_wpm REAL, burst_count INTEGER NOT NULL, rhythm REAL,
    PRIMARY KEY(install, day, mode)) WITHOUT ROWID;
"""
MODE_COLUMNS = ("net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm")


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


# ---------------------------------------------------------------------------------------------
# Storage. Both stores answer the same questions in the same shapes; the service above them does
# not know which one it has. An install is {id, handle, secret, hidden}, a board {code, name}, a
# day {day, goal_met, unranked, modes: {mode: {the seven figures}}}.


class SqliteStore:
    """One connection, opened for one request and wrapped in one transaction."""

    def __init__(self, path):
        db = sqlite3.connect(path, timeout=10, isolation_level=None)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA secure_delete=ON")
        db.executescript(SCHEMA)
        db.execute("INSERT OR IGNORE INTO boards(code, name) VALUES(?, ?)", (GLOBAL_BOARD, "Global"))
        self.db = db

    def begin(self):
        self.db.execute("BEGIN IMMEDIATE")

    def commit(self):
        self.db.execute("COMMIT")

    def rollback(self):
        self.db.execute("ROLLBACK")

    def close(self):
        self.db.close()

    def one(self, sql, values=()):
        return self.db.execute(sql, values).fetchone()

    # -- installs

    def install(self, install_id):
        row = self.one("SELECT * FROM installs WHERE id = ?", (install_id,))
        return row and {"id": row["id"], "handle": row["handle"], "secret": row["secret"], "hidden": bool(row["hidden"])}

    def add_install(self, install_id, handle, secret):
        """False when the handle, whatever its case, is taken."""
        if self.one("SELECT 1 FROM installs WHERE handle_key = ?", (handle.lower(),)):
            return False
        self.db.execute(
            "INSERT INTO installs(id, handle, handle_key, secret) VALUES(?,?,?,?)",
            (install_id, handle, handle.lower(), secret),
        )
        return True

    def set_hidden(self, install_id, hidden):
        self.db.execute("UPDATE installs SET hidden = ? WHERE id = ?", (int(hidden), install_id))

    def remove_install(self, install_id):
        self.db.execute("DELETE FROM installs WHERE id = ?", (install_id,))

    # -- boards and who is on them

    def board(self, code):
        row = self.one("SELECT * FROM boards WHERE code = ?", (code,))
        return row and {"code": row["code"], "name": row["name"]}

    def add_board(self, code, name):
        """False when the code is already a board."""
        if self.one("SELECT 1 FROM boards WHERE code = ?", (code,)):
            return False
        self.db.execute("INSERT INTO boards(code, name) VALUES(?, ?)", (code, name))
        return True

    def remove_board(self, code):
        self.db.execute("DELETE FROM boards WHERE code = ?", (code,))

    def boards_of(self, install_id):
        rows = self.db.execute(
            "SELECT b.code, b.name FROM memberships m JOIN boards b ON b.code = m.board WHERE m.install = ? ORDER BY b.code",
            (install_id,),
        )
        return [{"code": r["code"], "name": r["name"]} for r in rows]

    def add_member(self, code, install_id):
        self.db.execute("INSERT OR IGNORE INTO memberships(board, install) VALUES(?, ?)", (code, install_id))

    def remove_member(self, code, install_id):
        self.db.execute("DELETE FROM memberships WHERE board = ? AND install = ?", (code, install_id))

    def remove_memberships(self, install_id):
        self.db.execute("DELETE FROM memberships WHERE install = ?", (install_id,))

    def is_member(self, code, install_id):
        return self.one("SELECT 1 FROM memberships WHERE board = ? AND install = ?", (code, install_id)) is not None

    def board_has_members(self, code):
        return self.one("SELECT 1 FROM memberships WHERE board = ?", (code,)) is not None

    def on_any_board(self, install_id):
        return self.one("SELECT 1 FROM memberships WHERE install = ?", (install_id,)) is not None

    def members(self, code):
        rows = self.db.execute(
            "SELECT i.id, i.handle, i.hidden FROM memberships m JOIN installs i ON i.id = m.install WHERE m.board = ?",
            (code,),
        )
        return [{"id": r["id"], "handle": r["handle"], "hidden": bool(r["hidden"])} for r in rows]

    # -- days

    def board_days(self, code, first_day, last_day):
        """Every member's days in the period (all of them when `first_day` is None), by install."""
        where, values = "install IN (SELECT install FROM memberships WHERE board = ?)", [code]
        if first_day is not None:
            where += " AND day BETWEEN ? AND ?"
            values += [first_day, last_day]
        days = {}
        for r in self.db.execute(f"SELECT install, day, goal_met, unranked FROM days WHERE {where}", values):
            days[(r["install"], r["day"])] = {
                "day": r["day"], "goal_met": bool(r["goal_met"]), "unranked": bool(r["unranked"]), "modes": {},
            }
        for r in self.db.execute(f"SELECT * FROM day_modes WHERE {where}", values):
            day = days.get((r["install"], r["day"]))
            if day is not None:
                day["modes"][r["mode"]] = {key: r[key] for key in MODE_COLUMNS}
        by_install = {}
        for (install_id, _), day in days.items():
            by_install.setdefault(install_id, []).append(day)
        return by_install

    def put_day(self, install_id, day, goal_met, reason, modes):
        self.db.execute("DELETE FROM day_modes WHERE install = ? AND day = ?", (install_id, day))
        self.db.execute(
            "INSERT OR REPLACE INTO days(install, day, goal_met, unranked, reason) VALUES(?,?,?,?,?)",
            (install_id, day, int(goal_met), int(reason is not None), reason),
        )
        for mode, m in modes.items():
            self.db.execute(
                "INSERT INTO day_modes(install, day, mode, net_wpm, accuracy, active_minutes, clean_words,"
                " median_burst_wpm, burst_count, rhythm) VALUES(?,?,?,?,?,?,?,?,?,?)",
                (install_id, day, mode) + tuple(m[key] for key in MODE_COLUMNS),
            )

    def delete_days(self, install_id):
        self.db.execute("DELETE FROM day_modes WHERE install = ?", (install_id,))
        self.db.execute("DELETE FROM days WHERE install = ?", (install_id,))

    def count(self, what):
        """How many installs, boards, memberships, days or day_modes are stored. For tests."""
        return self.one(f"SELECT COUNT(*) FROM {what}")[0]


class MongoStore:
    """The same boards in MongoDB. One store, and so one connection pool, serves every request.

    A request's writes are not one transaction here. Each write is safe to repeat and the unique
    keys hold on their own (a handle, a board code, one membership per person and board, one
    document per person and day), so a request cut off half way leaves nothing a retry does not
    put right."""

    def __init__(self, uri, database=None):
        import pymongo  # Only this store needs it; the SQLite service stays standard library only.
        from pymongo.errors import DuplicateKeyError

        self.duplicate = DuplicateKeyError
        self.client = pymongo.MongoClient(uri, serverSelectionTimeoutMS=8000, appname="keystat-boards")
        db = self.client[database or os.environ.get("KEYSTAT_MONGO_DB", "keystat_boards")]
        self.installs, self.boards = db["installs"], db["boards"]
        self.memberships, self.days = db["memberships"], db["days"]
        self.installs.create_index("handle_key", unique=True)
        self.memberships.create_index([("board", 1), ("install", 1)], unique=True)
        self.memberships.create_index("install")
        self.days.create_index([("install", 1), ("day", 1)], unique=True)
        self.boards.update_one({"_id": GLOBAL_BOARD}, {"$setOnInsert": {"name": "Global"}}, upsert=True)

    def begin(self):
        pass

    commit = rollback = close = begin

    # -- installs

    def install(self, install_id):
        doc = self.installs.find_one({"_id": install_id})
        return doc and {"id": doc["_id"], "handle": doc["handle"], "secret": doc["secret"], "hidden": bool(doc["hidden"])}

    def add_install(self, install_id, handle, secret):
        try:
            self.installs.insert_one(
                {"_id": install_id, "handle": handle, "handle_key": handle.lower(), "secret": secret, "hidden": False}
            )
        except self.duplicate:
            return False
        return True

    def set_hidden(self, install_id, hidden):
        self.installs.update_one({"_id": install_id}, {"$set": {"hidden": bool(hidden)}})

    def remove_install(self, install_id):
        self.installs.delete_one({"_id": install_id})

    # -- boards and who is on them

    def board(self, code):
        doc = self.boards.find_one({"_id": code})
        return doc and {"code": doc["_id"], "name": doc["name"]}

    def add_board(self, code, name):
        try:
            self.boards.insert_one({"_id": code, "name": name})
        except self.duplicate:
            return False
        return True

    def remove_board(self, code):
        self.boards.delete_one({"_id": code})

    def boards_of(self, install_id):
        codes = sorted(m["board"] for m in self.memberships.find({"install": install_id}, {"board": 1}))
        names = {b["_id"]: b["name"] for b in self.boards.find({"_id": {"$in": codes}})}
        return [{"code": code, "name": names[code]} for code in codes if code in names]

    def add_member(self, code, install_id):
        self.memberships.update_one(
            {"board": code, "install": install_id}, {"$setOnInsert": {"board": code, "install": install_id}}, upsert=True
        )

    def remove_member(self, code, install_id):
        self.memberships.delete_one({"board": code, "install": install_id})

    def remove_memberships(self, install_id):
        self.memberships.delete_many({"install": install_id})

    def is_member(self, code, install_id):
        return self.memberships.find_one({"board": code, "install": install_id}, {"_id": 1}) is not None

    def board_has_members(self, code):
        return self.memberships.find_one({"board": code}, {"_id": 1}) is not None

    def on_any_board(self, install_id):
        return self.memberships.find_one({"install": install_id}, {"_id": 1}) is not None

    def member_ids(self, code):
        return [m["install"] for m in self.memberships.find({"board": code}, {"install": 1})]

    def members(self, code):
        found = self.installs.find({"_id": {"$in": self.member_ids(code)}}, {"handle": 1, "hidden": 1})
        return [{"id": d["_id"], "handle": d["handle"], "hidden": bool(d["hidden"])} for d in found]

    # -- days

    def board_days(self, code, first_day, last_day):
        query = {"install": {"$in": self.member_ids(code)}}
        if first_day is not None:
            query["day"] = {"$gte": first_day, "$lte": last_day}
        by_install = {}
        for d in self.days.find(query):
            by_install.setdefault(d["install"], []).append(
                {"day": d["day"], "goal_met": bool(d["goal_met"]), "unranked": bool(d["unranked"]), "modes": d["modes"]}
            )
        return by_install

    def put_day(self, install_id, day, goal_met, reason, modes):
        self.days.replace_one(
            {"install": install_id, "day": day},
            {"install": install_id, "day": day, "goal_met": bool(goal_met), "unranked": reason is not None,
             "reason": reason, "modes": modes},
            upsert=True,
        )

    def delete_days(self, install_id):
        self.days.delete_many({"install": install_id})

    def count(self, what):
        if what == "day_modes":
            return sum(len(d["modes"]) for d in self.days.find({}, {"modes": 1}))
        return getattr(self, what).count_documents({})


def is_mongo(address):
    return address.startswith(("mongodb://", "mongodb+srv://"))


def sign(secret, method, path, timestamp, body):
    """Hex HMAC-SHA256 of `method\\npath\\ntimestamp\\nbody`. `path` includes the query string."""
    message = b"\n".join([method.encode(), path.encode(), str(timestamp).encode(), body])
    return hmac.new(secret.encode(), message, hashlib.sha256).hexdigest()


# ---------------------------------------------------------------------------------------------
# Validation


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def number(entry, key, low, high, optional=False):
    value = entry[key]
    if value is None and optional:
        return None
    if not is_number(value) or not low <= value <= high:
        raise ApiError(400, f"{key} must be a number from {low} to {high}")
    return float(value)


def count(entry, key):
    value = entry[key]
    if not isinstance(value, int) or isinstance(value, bool) or not 0 <= value <= 10_000_000:
        raise ApiError(400, f"{key} must be a whole number, 0 or more")
    return value


def validate_day(body):
    """Checks a day's body and returns (modes, goal_met). Anything unexpected is refused, so a
    client cannot store fields the service never agreed to hold."""
    if not isinstance(body, dict) or set(body) != {"modes", "goal_met"}:
        raise ApiError(400, "body must have exactly the keys modes and goal_met")
    if not isinstance(body["goal_met"], bool):
        raise ApiError(400, "goal_met must be true or false")
    if not isinstance(body["modes"], dict):
        raise ApiError(400, "modes must be an object")
    modes = {}
    for mode, entry in body["modes"].items():
        if mode not in MODES:
            raise ApiError(400, f"unknown mode {mode!r}")
        if not isinstance(entry, dict) or set(entry) != MODE_KEYS:
            raise ApiError(400, f"{mode} must have exactly the keys {', '.join(sorted(MODE_KEYS))}")
        modes[mode] = {
            "net_wpm": number(entry, "net_wpm", 0, 300, optional=True),
            "accuracy": number(entry, "accuracy", 0, 1, optional=True),
            "active_minutes": number(entry, "active_minutes", 0, 960),
            "clean_words": count(entry, "clean_words"),
            "median_burst_wpm": number(entry, "median_burst_wpm", 0, 300, optional=True),
            "burst_count": count(entry, "burst_count"),
            "rhythm": number(entry, "rhythm", 0, 1000, optional=True),
        }
    return modes, body["goal_met"]


def plausibility(modes):
    """Why a day cannot be ranked, or None when nothing about it looks machine-made."""
    for mode, m in modes.items():
        if m["net_wpm"] is not None and m["net_wpm"] > MAX_PLAUSIBLE_NET_WPM:
            return f"net speed over {MAX_PLAUSIBLE_NET_WPM} WPM in {mode}"
        if m["active_minutes"] >= RHYTHM_CHECK_MINUTES:
            # Half an hour of typing always yields a rhythm figure, so a missing one is treated
            # like an inhuman one: leaving it out must not be a way past the check.
            if m["rhythm"] is None:
                return f"no rhythm figure for {mode}"
            if m["rhythm"] < MIN_HUMAN_RHYTHM:
                return f"near-identical key intervals in {mode}"
    return None


def parse_day(text):
    if not DAY.fullmatch(text):
        raise ApiError(400, "day must be yyyy-mm-dd")
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        raise ApiError(400, "day is not a real date")


def week_range(text):
    """`yyyy-Www` to its Monday and Sunday as day strings."""
    match = WEEK.fullmatch(text)
    if not match:
        raise ApiError(400, "week must be yyyy-Www or all")
    try:
        monday = datetime.date.fromisocalendar(int(match.group(1)), int(match.group(2)), 1)
    except ValueError:
        raise ApiError(400, "week is not a real week")
    return monday.isoformat(), (monday + datetime.timedelta(days=6)).isoformat()


def current_week(today=None):
    year, week, _ = (today or datetime.datetime.now(datetime.timezone.utc).date()).isocalendar()
    return f"{year}-W{week:02d}"


# ---------------------------------------------------------------------------------------------
# Ranking


def weighted_median(pairs):
    """The lowest value at which half of the total weight is reached. `pairs` is (value, weight)."""
    pairs = sorted((value, weight) for value, weight in pairs if weight > 0)
    total = sum(weight for _, weight in pairs)
    if total <= 0:
        return None
    running = 0
    for value, weight in pairs:
        running += weight
        if running * 2 >= total:
            return value
    return pairs[-1][0]


def figure(metric, mode_rows, goal_days):
    """One member's value for a metric, from their ranked days in the period."""
    if metric == "speed":
        value = weighted_median(
            (r["median_burst_wpm"], r["burst_count"]) for r in mode_rows if r["median_burst_wpm"] is not None
        )
        return None if value is None else round(value, 1)
    if metric == "accuracy":
        rows = [r for r in mode_rows if r["accuracy"] is not None and r["active_minutes"] > 0]
        weight = sum(r["active_minutes"] for r in rows)
        if weight <= 0:
            return None
        return round(sum(r["accuracy"] * r["active_minutes"] for r in rows) / weight, 4)
    return goal_days


def standing(days, mode, metric):
    """A member's figure for the period from their days in it, and why they are not ranked if
    they are not."""
    ranked = [d for d in days if not d["unranked"]]
    unranked_days = len(days) - len(ranked)
    mode_rows = [m for d in ranked for name, m in d["modes"].items() if mode == "all" or name == mode]
    active = round(sum(r["active_minutes"] for r in mode_rows), 1)
    goal_days = sum(1 for d in ranked if d["goal_met"])
    value = figure(metric, mode_rows, goal_days)

    reason = None
    if active < MIN_ACTIVE_MINUTES:
        reason = f"{active:g} of the {MIN_ACTIVE_MINUTES} active minutes needed"
        if unranked_days:
            reason += f"; {unranked_days} day(s) left out by the plausibility check"
    elif value is None:
        reason = "no figure for this metric yet"
    return {"value": value, "active_minutes": active, "unranked_days": unranked_days, "reason": reason}


def board_view(store, caller, board, week, mode, metric):
    """The board as one person sees it. `caller` is None for the public page, which gets the
    rows and no `you`."""
    if week == "all":
        first_day = last_day = None
    else:
        first_day, last_day = week_range(week)
    members = store.members(board["code"])
    days = store.board_days(board["code"], first_day, last_day)

    visible, own = [], None
    for member in members:
        s = standing(days.get(member["id"], []), mode, metric)
        if caller is not None and member["id"] == caller["id"]:
            own = (member, s)
        if s["reason"] is None and not member["hidden"]:
            visible.append({"handle": member["handle"], "value": s["value"], "active_minutes": s["active_minutes"]})

    visible.sort(key=lambda r: (-r["value"], r["handle"].lower()))
    rows = []
    for index, row in enumerate(visible):
        # Equal values share a rank; the next rank skips, as 1, 1, 3.
        rank = rows[-1]["rank"] if rows and rows[-1]["value"] == row["value"] else index + 1
        rows.append({"rank": rank, "handle": row["handle"], "value": row["value"], "active_minutes": row["active_minutes"]})

    view = {
        "board": {"code": board["code"], "name": board["name"]},
        "week": week, "mode": mode, "metric": metric, "notice": NOTICE, "rows": rows[:MAX_ROWS],
    }
    if caller is None:
        view["ranked"] = len(rows)
        return view

    member, s = own
    you = {
        "handle": member["handle"], "value": s["value"], "active_minutes": s["active_minutes"],
        "hidden": bool(member["hidden"]), "ranked": False, "rank": None, "reason": s["reason"],
    }
    if s["reason"] is None:
        # The place the caller holds, or would hold among the visible rows while hidden.
        you["rank"] = 1 + sum(1 for r in rows if r["value"] > s["value"])
        if member["hidden"]:
            you["reason"] = "your rank is hidden"
        else:
            you["ranked"] = True
    view["you"] = you
    return view


# ---------------------------------------------------------------------------------------------
# Requests


class Service:
    """The API, apart from HTTP framing. One instance serves every request. With SQLite each
    request opens its own connection and runs in one transaction; with MongoDB every request
    shares one store."""

    def __init__(self, address, clock=time.time):
        self.address = address
        self.clock = clock
        self.shared = MongoStore(address) if is_mongo(address) else None
        if self.shared is None:
            SqliteStore(address).close()

    def open(self):
        return self.shared or SqliteStore(self.address)

    def handle(self, method, target, headers, body):
        """Returns (status, JSON-ready object). `target` is the request path with its query."""
        store = self.open()
        try:
            store.begin()
            try:
                result = self.route(store, method, target, headers, body)
                store.commit()
                return result
            except BaseException:
                store.rollback()
                raise
        except ApiError as error:
            return error.status, {"error": error.message}
        finally:
            store.close()

    def authenticate(self, store, method, target, headers, body):
        install_id = headers.get("X-Keystat-Install", "")
        timestamp = headers.get("X-Keystat-Timestamp", "")
        signature = headers.get("X-Keystat-Signature", "")
        refused = ApiError(401, "request is not signed by a known install")
        if not install_id or not timestamp.isdigit() or not signature:
            raise refused
        if abs(self.clock() - int(timestamp)) > MAX_CLOCK_SKEW_SECONDS:
            raise ApiError(401, "timestamp is more than 5 minutes off")
        install = store.install(install_id)
        # An unknown install is checked against a throwaway secret, so it takes as long to refuse
        # as a wrong signature does.
        secret = install["secret"] if install else secrets.token_hex(32)
        expected = sign(secret, method, target, timestamp, body)
        if not hmac.compare_digest(expected.encode(), signature.encode()) or install is None:
            raise refused
        return install

    def route(self, store, method, target, headers, body):
        parts = urlsplit(target)
        segments = [s for s in parts.path.split("/") if s]
        if len(segments) < 2 or segments[0] != "v1":
            raise ApiError(404, "no such endpoint")
        segments = segments[1:]
        query = parse_qs(parts.query)

        if segments == ["installs"] and method == "POST":
            return self.register(store, parse_json(body))
        # The one thing anyone may read: the global board, without a `you`.
        if segments == ["public", GLOBAL_BOARD] and method == "GET":
            return 200, self.view(store, None, self.board(store, GLOBAL_BOARD), query)

        caller = self.authenticate(store, method, target, headers, body)

        if segments == ["me"]:
            if method == "GET":
                return self.me(store, caller)
            if method == "PUT":
                return self.set_hidden(store, caller, parse_json(body))
            if method == "DELETE":
                return self.delete_me(store, caller)
        elif segments == ["boards"] and method == "POST":
            return self.create_board(store, caller, parse_json(body))
        elif len(segments) == 2 and segments[0] == "boards" and method == "GET":
            return self.read_board(store, caller, segments[1], query)
        elif len(segments) == 3 and segments[0] == "boards" and segments[2] == "join" and method == "POST":
            return self.join(store, caller, segments[1])
        elif len(segments) == 3 and segments[0] == "boards" and segments[2] == "membership" and method == "DELETE":
            return self.leave(store, caller, segments[1])
        elif len(segments) == 2 and segments[0] == "days" and method == "PUT":
            return self.put_day(store, caller, segments[1], parse_json(body))
        raise ApiError(404, "no such endpoint")

    # -- installs

    def register(self, store, body):
        if not isinstance(body, dict) or set(body) != {"handle"} or not isinstance(body["handle"], str):
            raise ApiError(400, "body must be {\"handle\": \"...\"}")
        handle = body["handle"]
        if not HANDLE.fullmatch(handle):
            raise ApiError(400, "a handle is 3 to 24 of A-Z a-z 0-9 _ -")
        install_id, secret = secrets.token_hex(16), secrets.token_hex(32)
        if not store.add_install(install_id, handle, secret):
            raise ApiError(409, "that handle is taken")
        return 201, {"install_id": install_id, "secret": secret}

    def me(self, store, caller):
        return 200, {"handle": caller["handle"], "hidden": caller["hidden"], "boards": store.boards_of(caller["id"])}

    def set_hidden(self, store, caller, body):
        if not isinstance(body, dict) or set(body) != {"hidden"} or not isinstance(body["hidden"], bool):
            raise ApiError(400, "body must be {\"hidden\": true or false}")
        store.set_hidden(caller["id"], body["hidden"])
        return 200, {"hidden": body["hidden"]}

    def delete_me(self, store, caller):
        boards = [b["code"] for b in store.boards_of(caller["id"])]
        store.delete_days(caller["id"])
        store.remove_memberships(caller["id"])
        store.remove_install(caller["id"])
        for code in boards:
            self.drop_if_empty(store, code)
        return 200, {"deleted": True}

    # -- boards

    def board(self, store, code):
        board = store.board(code.lower())
        if board is None:
            raise ApiError(404, "no board has that code")
        return board

    def drop_if_empty(self, store, code):
        """A board nobody is on any more is removed. The global board always stays."""
        if code != GLOBAL_BOARD and not store.board_has_members(code):
            store.remove_board(code)

    def create_board(self, store, caller, body):
        if not isinstance(body, dict) or set(body) != {"name"} or not isinstance(body["name"], str):
            raise ApiError(400, "body must be {\"name\": \"...\"}")
        name = " ".join(body["name"].split())
        if not 1 <= len(name) <= 40 or not name.isprintable():
            raise ApiError(400, "a board name is 1 to 40 printable characters")
        while True:
            code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
            if store.add_board(code, name):
                break
        # The creator is a member like any other: nothing records who made the board.
        store.add_member(code, caller["id"])
        return 201, {"code": code}

    def join(self, store, caller, code):
        board = self.board(store, code)
        store.add_member(board["code"], caller["id"])
        return 200, board

    def leave(self, store, caller, code):
        board = self.board(store, code)
        if not store.is_member(board["code"], caller["id"]):
            raise ApiError(403, "you are not on that board")
        store.remove_member(board["code"], caller["id"])
        self.drop_if_empty(store, board["code"])
        # Off every board, nothing this person sent has a reason to stay.
        days_deleted = not store.on_any_board(caller["id"])
        if days_deleted:
            store.delete_days(caller["id"])
        return 200, {"left": board["code"], "days_deleted": days_deleted}

    def view(self, store, caller, board, query):
        week = query.get("week", [current_week()])[0]
        mode = query.get("mode", ["all"])[0]
        metric = query.get("metric", ["speed"])[0]
        if mode != "all" and mode not in MODES:
            raise ApiError(400, "mode must be all or one of " + ", ".join(MODES))
        if metric not in METRICS:
            raise ApiError(400, "metric must be one of " + ", ".join(METRICS))
        return board_view(store, caller, board, week, mode, metric)

    def read_board(self, store, caller, code, query):
        board = self.board(store, code)
        if not store.is_member(board["code"], caller["id"]):
            raise ApiError(403, "only members may read a board")
        return 200, self.view(store, caller, board, query)

    # -- days

    def put_day(self, store, caller, day_text, body):
        day = parse_day(day_text)
        # A day ahead of the server's date is allowed for clients east of it, and no further.
        today = datetime.datetime.fromtimestamp(self.clock(), datetime.timezone.utc).date()
        if day > today + datetime.timedelta(days=1):
            raise ApiError(400, "day is in the future")
        modes, goal_met = validate_day(body)
        # Nothing is published until the person is on a board.
        if not store.on_any_board(caller["id"]):
            raise ApiError(409, "join a board before sending days")
        reason = plausibility(modes)
        store.put_day(caller["id"], day_text, goal_met, reason, modes)
        return 200, {"day": day_text, "ranked": reason is None, "reason": reason}


def reject_constant(text):
    raise ValueError(f"{text} is not allowed")


def parse_json(body):
    try:
        # NaN and Infinity are not JSON; Python reads them unless told not to.
        return json.loads(body.decode("utf-8"), parse_constant=reject_constant)
    except (ValueError, UnicodeDecodeError):
        raise ApiError(400, "body is not JSON")


PAGE_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "public", "index.html")
# The public board changes when someone's day arrives; a minute's wait is the price of not asking
# the database on every page view.
PUBLIC_CACHE = "public, max-age=30, s-maxage=60"


def is_public(target):
    return urlsplit(target).path.rstrip("/") == f"/v1/public/{GLOBAL_BOARD}"


def make_handler(service, serve_page=True):
    """`serve_page` is for running on one machine; on Vercel the page is a static file."""

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "keystat-boards"

        def send(self, status, data, content_type, cache):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", cache)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(data)

        def respond(self, status, payload, cache="no-store"):
            self.send(status, json.dumps(payload, separators=(",", ":")).encode(), "application/json", cache)

        def serve(self):
            length = self.headers.get("Content-Length", "0")
            if not length.isdigit():
                self.close_connection = True
                return self.respond(400, {"error": "bad Content-Length"})
            if int(length) >= MAX_BODY_BYTES:
                # The body is not read, so the connection cannot be reused.
                self.close_connection = True
                return self.respond(413, {"error": "body must be under 8 KB"})
            body = self.rfile.read(int(length)) if int(length) else b""
            if serve_page and self.command == "GET" and urlsplit(self.path).path == "/":
                with open(PAGE_PATH, "rb") as page:
                    return self.send(200, page.read(), "text/html; charset=utf-8", "no-cache")
            try:
                status, payload = service.handle(self.command, self.path, self.headers, body)
            except Exception:
                # The cause goes to the server's own log; the caller learns only that it failed.
                self.log_error("unhandled error serving %s %s", self.command, urlsplit(self.path).path)
                traceback.print_exc()
                status, payload = 500, {"error": "the server failed"}
            self.respond(status, payload, PUBLIC_CACHE if status == 200 and is_public(self.path) else "no-store")

        do_GET = do_POST = do_PUT = do_DELETE = serve

    return Handler


def main():
    parser = argparse.ArgumentParser(description="Keystat leaderboard service")
    parser.add_argument(
        "--db", default=os.environ.get("KEYSTAT_BOARDS_DB"),
        help="SQLite file to keep the boards in, or a mongodb:// address (default: $KEYSTAT_BOARDS_DB)",
    )
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--host", default="127.0.0.1")
    args = parser.parse_args()
    if not args.db:
        parser.error("give --db, or set KEYSTAT_BOARDS_DB")
    server = ThreadingHTTPServer((args.host, args.port), make_handler(Service(args.db)))
    print(f"keystat-boards listening on http://{args.host}:{server.server_address[1]}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
