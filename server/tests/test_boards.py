"""Tests for the leaderboard service. Run: python3 -m unittest discover -s server/tests"""

import http.client
import json
import os
import sys
import tempfile
import threading
import unittest
import uuid
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import keystat_boards as kb  # noqa: E402

# Thursday of ISO week 2026-W50 (Monday 7 December to Sunday 13 December), at noon UTC.
NOW = 1796904000
WEEK = "2026-W50"


def mode(net=60.0, accuracy=0.95, minutes=70.0, words=900, median=62.0, bursts=40, rhythm=0.45):
    return {
        "net_wpm": net, "accuracy": accuracy, "active_minutes": minutes, "clean_words": words,
        "median_burst_wpm": median, "burst_count": bursts, "rhythm": rhythm,
    }


class Client:
    """Signs requests the way an install does and hands them to the service."""

    def __init__(self, service, install_id, secret):
        self.service, self.install_id, self.secret = service, install_id, secret

    def call(self, method, path, body=None, timestamp=None, signature=None):
        data = b"" if body is None else json.dumps(body).encode()
        timestamp = str(int(self.service.clock()) if timestamp is None else timestamp)
        headers = {
            "X-Keystat-Install": self.install_id,
            "X-Keystat-Timestamp": timestamp,
            "X-Keystat-Signature": signature or kb.sign(self.secret, method, path, timestamp, data),
        }
        return self.service.handle(method, path, headers, data)


# Set KEYSTAT_TEST_MONGO to a mongodb:// address to run every test against MongoDB as well as it
# runs against SQLite. Each test gets a database of its own, dropped afterwards.
MONGO = os.environ.get("KEYSTAT_TEST_MONGO")


class BoardsTestCase(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.now = NOW
        if MONGO:
            self.database = "keystat_test_" + uuid.uuid4().hex
            os.environ["KEYSTAT_MONGO_DB"] = self.database
            self.address = MONGO
        else:
            self.address = os.path.join(self.directory.name, "boards.sqlite")
        self.service = kb.Service(self.address, clock=lambda: self.now)

    def tearDown(self):
        if MONGO:
            self.service.shared.client.drop_database(self.database)
            self.service.shared.client.close()
        self.directory.cleanup()

    def rows(self, table):
        store = self.service.open()
        try:
            return store.count(table)
        finally:
            store.close()

    def register(self, handle):
        status, body = self.service.handle("POST", "/v1/installs", {}, json.dumps({"handle": handle}).encode())
        self.assertEqual(status, 201, body)
        return Client(self.service, body["install_id"], body["secret"])

    def ok(self, result, status=200):
        self.assertEqual(result[0], status, result[1])
        return result[1]

    def refused(self, result, status):
        self.assertEqual(result[0], status, result[1])
        self.assertIn("error", result[1])
        return result[1]["error"]

    def member(self, handle, board="global"):
        client = self.register(handle)
        self.ok(client.call("POST", f"/v1/boards/{board}/join"))
        return client

    def put(self, client, day, goal_met=True, **modes):
        return client.call("PUT", f"/v1/days/{day}", {"modes": modes or {"prose": mode()}, "goal_met": goal_met})

    def view(self, client, board="global", week=WEEK, mode="all", metric="speed"):
        return self.ok(client.call("GET", f"/v1/boards/{board}?week={week}&mode={mode}&metric={metric}"))


class Installs(BoardsTestCase):
    def test_register_returns_credentials(self):
        status, body = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"ada_1"}')
        self.assertEqual(status, 201)
        self.assertEqual(set(body), {"install_id", "secret"})

    def test_handle_rules(self):
        for handle in ["ab", "a" * 25, "has space", "dot.dot", "émile", "", "a@b.co"]:
            status, _ = self.service.handle("POST", "/v1/installs", {}, json.dumps({"handle": handle}).encode())
            self.assertEqual(status, 400, handle)
        for handle in ["abc", "A-b_9", "x" * 24]:
            self.register(handle)

    def test_handles_are_unique_whatever_the_case(self):
        self.register("Ada")
        status, _ = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"aDA"}')
        self.assertEqual(status, 409)

    def test_extra_fields_are_refused(self):
        status, _ = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"ada","email":"a@b.co"}')
        self.assertEqual(status, 400)


class Signing(BoardsTestCase):
    def test_signed_request_is_accepted(self):
        self.ok(self.register("ada").call("GET", "/v1/me"))

    def test_bad_signature_is_refused(self):
        ada = self.register("ada")
        self.refused(ada.call("GET", "/v1/me", signature="0" * 64), 401)

    def test_signature_from_another_install_is_refused(self):
        ada, bob = self.register("ada"), self.register("bob")
        forged = Client(self.service, ada.install_id, bob.secret)
        self.refused(forged.call("GET", "/v1/me"), 401)

    def test_signature_covers_method_path_and_body(self):
        ada = self.member("ada")
        timestamp = str(self.now)
        signature = kb.sign(ada.secret, "PUT", "/v1/me", timestamp, b'{"hidden":false}')
        headers = {"X-Keystat-Install": ada.install_id, "X-Keystat-Timestamp": timestamp, "X-Keystat-Signature": signature}
        self.assertEqual(self.service.handle("PUT", "/v1/me", headers, b'{"hidden":false}')[0], 200)
        self.assertEqual(self.service.handle("PUT", "/v1/me", headers, b'{"hidden":true}')[0], 401)
        self.assertEqual(self.service.handle("DELETE", "/v1/me", headers, b'{"hidden":false}')[0], 401)
        self.assertEqual(self.service.handle("PUT", "/v1/me?x=1", headers, b'{"hidden":false}')[0], 401)

    def test_stale_and_future_timestamps_are_refused(self):
        ada = self.register("ada")
        self.ok(ada.call("GET", "/v1/me", timestamp=self.now - 299))
        self.ok(ada.call("GET", "/v1/me", timestamp=self.now + 299))
        self.refused(ada.call("GET", "/v1/me", timestamp=self.now - 301), 401)
        self.refused(ada.call("GET", "/v1/me", timestamp=self.now + 301), 401)

    def test_missing_headers_and_unknown_install_are_refused(self):
        self.assertEqual(self.service.handle("GET", "/v1/me", {}, b"")[0], 401)
        ghost = Client(self.service, "f" * 32, "0" * 64)
        self.refused(ghost.call("GET", "/v1/me"), 401)

    def test_signatures_are_compared_in_constant_time(self):
        calls = []
        original = kb.hmac.compare_digest
        kb.hmac.compare_digest = lambda a, b: calls.append(1) or original(a, b)
        try:
            self.register("ada").call("GET", "/v1/me", signature="0" * 64)
        finally:
            kb.hmac.compare_digest = original
        self.assertEqual(len(calls), 1)


class Boards(BoardsTestCase):
    def test_global_board_always_exists(self):
        ada = self.register("ada")
        self.assertEqual(self.ok(ada.call("POST", "/v1/boards/global/join"))["code"], "global")

    def test_create_joins_the_creator_with_an_eight_character_code(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "  Friday   typists "}), 201)["code"]
        self.assertEqual(len(code), 8)
        me = self.ok(ada.call("GET", "/v1/me"))
        self.assertEqual(me["boards"], [{"code": code, "name": "Friday typists"}])

    def test_board_names_are_checked(self):
        ada = self.register("ada")
        for name in ["", "   ", "x" * 41, "bell\u0007"]:
            self.refused(ada.call("POST", "/v1/boards", {"name": name}), 400)

    def test_only_members_may_read(self):
        ada, bob = self.register("ada"), self.register("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.refused(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"), 403)
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        self.ok(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"))

    def test_unknown_board_is_not_found(self):
        ada = self.register("ada")
        self.refused(ada.call("GET", "/v1/boards/nosuchbd"), 404)
        self.refused(ada.call("POST", "/v1/boards/nosuchbd/join"), 404)

    def test_creator_has_no_extra_powers(self):
        """There is no endpoint to remove a member, rename or delete a board, or list members' days."""
        ada, bob = self.register("ada"), self.register("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        for method, path in [
            ("DELETE", f"/v1/boards/{code}"), ("PUT", f"/v1/boards/{code}"),
            ("DELETE", f"/v1/boards/{code}/members/bob"), ("GET", f"/v1/boards/{code}/members"),
            ("GET", "/v1/days/2026-12-08"), ("GET", "/v1/installs"), ("GET", "/v1/boards"),
        ]:
            self.refused(ada.call(method, path), 404)
        # The creator leaving changes nothing for the others.
        self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))
        self.ok(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"))

    def test_leaving_a_board_you_are_not_on_is_refused(self):
        ada = self.register("ada")
        self.refused(ada.call("DELETE", "/v1/boards/global/membership"), 403)

    def test_an_empty_board_is_removed_but_global_stays(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Solo"}), 201)["code"]
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))
        self.refused(ada.call("POST", f"/v1/boards/{code}/join"), 404)
        self.ok(ada.call("DELETE", "/v1/boards/global/membership"))
        self.ok(ada.call("POST", "/v1/boards/global/join"))


class Days(BoardsTestCase):
    def test_days_need_a_board_first(self):
        ada = self.register("ada")
        self.refused(self.put(ada, "2026-12-08"), 409)
        self.assertEqual(self.rows("days"), 0)

    def test_put_replaces_the_day(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-08", prose=mode(), coding=mode()))
        self.assertEqual(self.rows("day_modes"), 2)
        self.ok(self.put(ada, "2026-12-08", chat=mode()))
        self.assertEqual(self.rows("day_modes"), 1)
        self.assertEqual(self.rows("days"), 1)

    def test_every_allowed_mode_is_accepted_and_others_refused(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-08", **{m: mode(minutes=10) for m in kb.MODES}))
        self.refused(self.put(ada, "2026-12-08", gaming=mode()), 400)

    def test_out_of_range_values_are_refused(self):
        ada = self.member("ada")
        bad = [
            mode(net=300.1), mode(net=-1), mode(accuracy=1.01), mode(accuracy=-0.1), mode(minutes=960.5),
            mode(minutes=-1), mode(words=-1), mode(bursts=-1), mode(words=1.5), mode(net="60"), mode(minutes=None),
            mode(net=True), mode(median=301), mode(rhythm=-0.1),
        ]
        for entry in bad:
            self.refused(self.put(ada, "2026-12-08", prose=entry), 400)
        self.assertEqual(self.rows("days"), 0)
        self.ok(self.put(ada, "2026-12-08", prose=mode(net=300, accuracy=1, minutes=960)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(net=None, accuracy=None, minutes=0, median=None, rhythm=None)))

    def test_anything_beyond_the_agreed_fields_is_refused(self):
        ada = self.member("ada")
        extra = dict(mode(), app="Xcode")
        self.refused(self.put(ada, "2026-12-08", prose=extra), 400)
        missing = mode()
        del missing["rhythm"]
        self.refused(self.put(ada, "2026-12-08", prose=missing), 400)
        body = {"modes": {"prose": mode()}, "goal_met": True, "keys": {"a": 12}}
        self.refused(ada.call("PUT", "/v1/days/2026-12-08", body), 400)
        self.refused(ada.call("PUT", "/v1/days/2026-12-08", {"modes": {"prose": mode()}, "goal_met": 1}), 400)

    def test_nan_and_infinity_are_refused(self):
        ada = self.member("ada")
        body = json.dumps({"modes": {"prose": mode()}, "goal_met": True}).replace("60.0", "NaN").encode()
        timestamp = str(self.now)
        headers = {
            "X-Keystat-Install": ada.install_id, "X-Keystat-Timestamp": timestamp,
            "X-Keystat-Signature": kb.sign(ada.secret, "PUT", "/v1/days/2026-12-08", timestamp, body),
        }
        self.assertEqual(self.service.handle("PUT", "/v1/days/2026-12-08", headers, body)[0], 400)

    def test_bad_days_are_refused(self):
        ada = self.member("ada")
        for day in ["2026-13-01", "2026-02-30", "20261208", "tomorrow", "2026-12-12"]:
            self.refused(self.put(ada, day), 400)
        # One day ahead of the server's date is somebody's today.
        self.ok(self.put(ada, "2026-12-11"))

    def test_plausibility_marks_days_unranked(self):
        ada = self.member("ada")
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(net=221)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(net=220)))["ranked"])
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.049, minutes=30)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.049, minutes=29.9)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.05, minutes=30)))["ranked"])
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=None, minutes=30)))["ranked"])
        # One implausible mode leaves the whole day out.
        result = self.ok(self.put(ada, "2026-12-07", prose=mode(), coding=mode(net=250)))
        self.assertFalse(result["ranked"])
        self.assertIn("coding", result["reason"])


class Ranking(BoardsTestCase):
    def test_response_shape(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07"))
        self.ok(self.put(ada, "2026-12-08"))
        view = self.view(ada)
        self.assertEqual(set(view), {"board", "week", "mode", "metric", "notice", "rows", "you"})
        self.assertEqual(view["notice"], "Boards are for fun, not prizes.")
        self.assertEqual(view["board"], {"code": "global", "name": "Global"})
        self.assertEqual((view["week"], view["mode"], view["metric"]), (WEEK, "all", "speed"))
        self.assertEqual(view["rows"], [{"rank": 1, "handle": "ada", "value": 62.0, "active_minutes": 140.0}])
        self.assertEqual(set(view["rows"][0]), {"rank", "handle", "value", "active_minutes"})
        self.assertEqual(view["you"]["rank"], 1)
        self.assertTrue(view["you"]["ranked"])
        self.assertIsNone(view["you"]["reason"])

    def test_needs_120_active_minutes_in_the_week_and_mode(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=119)))
        view = self.view(ada)
        self.assertEqual(view["rows"], [])
        self.assertFalse(view["you"]["ranked"])
        self.assertIn("119 of the 120", view["you"]["reason"])
        self.assertEqual(view["you"]["value"], 62.0)
        self.ok(self.put(ada, "2026-12-08", coding=mode(minutes=1)))
        self.assertEqual(len(self.view(ada)["rows"]), 1)
        # In prose alone the 120 minutes are not there.
        self.assertEqual(self.view(ada, mode="prose")["rows"], [])
        self.assertEqual(self.view(ada, mode="coding")["you"]["active_minutes"], 1.0)

    def test_a_week_runs_monday_to_sunday(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-06", prose=mode(minutes=200)))   # Sunday of the week before
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=60)))    # Monday
        self.assertEqual(self.view(ada)["you"]["active_minutes"], 60.0)
        self.assertEqual(self.view(ada, week="2026-W49")["you"]["active_minutes"], 200.0)
        self.assertEqual(self.view(ada, week="all")["you"]["active_minutes"], 260.0)
        self.assertEqual(len(self.view(ada, week="all")["rows"]), 1)

    def test_week_defaults_to_the_current_one_and_bad_queries_are_refused(self):
        ada = self.member("ada")
        self.assertEqual(kb.current_week(kb.datetime.date(2026, 12, 10)), WEEK)
        self.refused(ada.call("GET", "/v1/boards/global?week=2026-50"), 400)
        self.refused(ada.call("GET", "/v1/boards/global?week=2026-W60"), 400)
        self.refused(ada.call("GET", f"/v1/boards/global?week={WEEK}&mode=gaming"), 400)
        self.refused(ada.call("GET", f"/v1/boards/global?week={WEEK}&metric=keys"), 400)

    def test_speed_is_the_burst_weighted_median_of_daily_medians(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=50, bursts=10)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(median=70, bursts=10)))
        self.ok(self.put(ada, "2026-12-09", prose=mode(median=90, bursts=30)))
        # Weights 10, 10, 30: half of 50 is reached inside the 90 group.
        self.assertEqual(self.view(ada)["you"]["value"], 90.0)
        self.ok(self.put(ada, "2026-12-09", prose=mode(median=90, bursts=5)))
        self.assertEqual(self.view(ada)["you"]["value"], 70.0)
        self.assertEqual(kb.weighted_median([(1, 1), (2, 1)]), 1)
        self.assertIsNone(kb.weighted_median([(50, 0)]))

    def test_accuracy_is_weighted_by_active_minutes(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(accuracy=0.9, minutes=100)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(accuracy=1.0, minutes=300)))
        self.assertEqual(self.view(ada, metric="accuracy")["you"]["value"], 0.975)

    def test_consistency_counts_days_the_goal_was_met(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", goal_met=True))
        self.ok(self.put(ada, "2026-12-08", goal_met=False))
        self.ok(self.put(ada, "2026-12-09", goal_met=True))
        self.assertEqual(self.view(ada, metric="consistency")["rows"][0]["value"], 2)

    def test_ranks_order_and_ties(self):
        people = {"ada": 80, "bob": 70, "cyd": 80, "dee": 60}
        clients = {}
        for handle, median in people.items():
            clients[handle] = self.member(handle)
            self.ok(self.put(clients[handle], "2026-12-07", prose=mode(median=median, minutes=130)))
        rows = self.view(clients["dee"])["rows"]
        self.assertEqual([(r["rank"], r["handle"]) for r in rows], [(1, "ada"), (1, "cyd"), (3, "bob"), (4, "dee")])
        self.assertEqual(self.view(clients["dee"])["you"]["rank"], 4)

    def test_hidden_members_are_left_out_but_see_their_own_figure(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=80, minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(median=70, minutes=130)))
        self.assertEqual(self.ok(ada.call("PUT", "/v1/me", {"hidden": True})), {"hidden": True})
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["bob"])
        self.assertEqual(self.view(bob)["rows"][0]["rank"], 1)
        own = self.view(ada)
        self.assertEqual([r["handle"] for r in own["rows"]], ["bob"])
        self.assertEqual(own["you"]["value"], 80.0)
        self.assertTrue(own["you"]["hidden"])
        self.assertFalse(own["you"]["ranked"])
        self.assertEqual(own["you"]["reason"], "your rank is hidden")
        self.ok(ada.call("PUT", "/v1/me", {"hidden": False}))
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["ada", "bob"])
        self.refused(ada.call("PUT", "/v1/me", {"hidden": "yes"}), 400)

    def test_unranked_days_are_left_out(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(bob, "2026-12-07", prose=mode(median=70, minutes=130)))
        self.ok(self.put(ada, "2026-12-07", prose=mode(net=250, median=250, minutes=130, bursts=500)))
        view = self.view(ada)
        self.assertEqual([r["handle"] for r in view["rows"]], ["bob"])
        self.assertFalse(view["you"]["ranked"])
        self.assertIn("plausibility", view["you"]["reason"])
        # A plausible day beside it counts on its own; the macro day adds nothing to any figure.
        self.ok(self.put(ada, "2026-12-08", prose=mode(median=60, minutes=130)))
        view = self.view(ada)
        self.assertEqual(view["you"]["value"], 60.0)
        self.assertEqual(view["you"]["active_minutes"], 130.0)
        self.assertEqual(self.view(ada, metric="consistency")["you"]["value"], 1)

    def test_rows_never_carry_more_than_the_four_fields(self):
        ada, bob = self.member("ada"), self.member("bob")
        for client in (ada, bob):
            self.ok(self.put(client, "2026-12-07", prose=mode(minutes=130)))
        text = json.dumps(self.view(bob))
        self.assertNotIn(ada.install_id, text)
        self.assertNotIn(ada.secret, text)
        for row in self.view(bob)["rows"]:
            self.assertEqual(set(row), {"rank", "handle", "value", "active_minutes"})


class Leaving(BoardsTestCase):
    def test_leaving_the_last_board_deletes_days_at_once(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        self.ok(self.put(ada, "2026-12-07"))
        self.assertFalse(self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))["days_deleted"])
        self.assertEqual(self.rows("days"), 1)
        self.assertTrue(self.ok(ada.call("DELETE", "/v1/boards/global/membership"))["days_deleted"])
        self.assertEqual(self.rows("days"), 0)
        self.assertEqual(self.rows("day_modes"), 0)
        # The install is still there, so the person can join again.
        self.ok(ada.call("GET", "/v1/me"))

    def test_delete_me_removes_install_memberships_and_days(self):
        ada, bob = self.member("ada"), self.member("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Solo"}), 201)["code"]
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=130)))
        self.assertEqual(self.ok(ada.call("DELETE", "/v1/me")), {"deleted": True})
        # Bob, his membership of the global board and his one day are all that is left.
        for table, left in [("installs", 1), ("memberships", 1), ("days", 1), ("day_modes", 1), ("boards", 1)]:
            self.assertEqual(self.rows(table), left, table)
        self.refused(ada.call("GET", "/v1/me"), 401)
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["bob"])
        # The handle is free again.
        self.register("ada")


class PublicBoard(BoardsTestCase):
    def public(self, query=f"?week={WEEK}"):
        return self.service.handle("GET", "/v1/public/global" + query, {}, b"")

    def test_anyone_may_read_the_global_board_and_gets_no_you(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130, median=70.0)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=130, median=80.0)))
        view = self.ok(self.public())
        self.assertEqual(set(view), {"board", "week", "mode", "metric", "notice", "rows", "ranked"})
        self.assertEqual([(r["rank"], r["handle"], r["value"]) for r in view["rows"]], [(1, "bob", 80.0), (2, "ada", 70.0)])
        self.assertEqual(view["ranked"], 2)
        for row in view["rows"]:
            self.assertEqual(set(row), {"rank", "handle", "value", "active_minutes"})

    def test_hidden_members_and_short_weeks_are_not_shown(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=30)))
        self.ok(ada.call("PUT", "/v1/me", {"hidden": True}))
        self.assertEqual(self.ok(self.public())["rows"], [])

    def test_mode_metric_and_week_are_checked(self):
        self.ok(self.public("?mode=coding&metric=accuracy&week=all"))
        self.ok(self.public(""))
        self.refused(self.public("?mode=nope"), 400)
        self.refused(self.public("?metric=nope"), 400)
        self.refused(self.public("?week=nope"), 400)

    def test_no_other_board_and_nothing_else_is_public(self):
        ada = self.member("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.refused(self.service.handle("GET", f"/v1/public/{code}", {}, b""), 401)
        self.refused(self.service.handle("GET", f"/v1/boards/{code}", {}, b""), 401)
        self.refused(self.service.handle("GET", "/v1/boards/global", {}, b""), 401)
        self.refused(self.service.handle("GET", "/v1/me", {}, b""), 401)
        self.refused(self.service.handle("POST", "/v1/public/global", {}, b""), 401)


class OverHTTP(unittest.TestCase):
    """The same service behind a real socket on localhost."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        service = kb.Service(os.path.join(self.directory.name, "boards.sqlite"))
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), kb.make_handler(service))
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.port = self.server.server_address[1]

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.directory.cleanup()

    def request(self, method, path, body=b"", headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request(method, path, body=body, headers=headers or {})
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def test_register_sign_and_read(self):
        status, credentials = self.request("POST", "/v1/installs", b'{"handle":"ada"}')
        self.assertEqual(status, 201)
        timestamp = str(int(kb.time.time()))
        path = "/v1/me"
        headers = {
            "X-Keystat-Install": credentials["install_id"], "X-Keystat-Timestamp": timestamp,
            "X-Keystat-Signature": kb.sign(credentials["secret"], "GET", path, timestamp, b""),
        }
        self.assertEqual(self.request("GET", path, headers=headers), (200, {"handle": "ada", "hidden": False, "boards": []}))
        headers["X-Keystat-Signature"] = "0" * 64
        self.assertEqual(self.request("GET", path, headers=headers)[0], 401)

    def test_body_of_8_kb_or_more_is_refused(self):
        status, body = self.request("POST", "/v1/installs", b" " * 8192)
        self.assertEqual(status, 413)
        status, _ = self.request("POST", "/v1/installs", b'{"handle":"ada"}' + b" " * 8000)
        self.assertEqual(status, 201)

    def test_unknown_paths_and_unsigned_requests(self):
        self.assertEqual(self.request("GET", "/nope")[0], 404)
        self.assertEqual(self.request("POST", "/")[0], 404)
        self.assertEqual(self.request("GET", "/v1/boards/global")[0], 401)


class PageAndCaching(OverHTTP):
    def raw(self, path):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            connection.close()

    def test_the_page_is_served_at_the_root(self):
        status, headers, body = self.raw("/")
        self.assertEqual(status, 200)
        self.assertTrue(headers["Content-Type"].startswith("text/html"))
        self.assertIn(b"/v1/public/global", body)

    def test_only_the_public_board_may_be_cached(self):
        status, headers, _ = self.raw("/v1/public/global")
        self.assertEqual(status, 200)
        self.assertIn("s-maxage", headers["Cache-Control"])
        self.assertEqual(self.raw("/v1/public/global?mode=nope")[1]["Cache-Control"], "no-store")
        self.assertEqual(self.raw("/v1/me")[1]["Cache-Control"], "no-store")


class BehindVercel(unittest.TestCase):
    """`api/index.py` puts back the path the caller signed."""

    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "api"))
        saved = os.environ.pop("MONGODB_URI", None)
        try:
            import index
        finally:
            if saved is not None:
                os.environ["MONGODB_URI"] = saved
        cls.index = index

    def test_the_signed_path_is_restored(self):
        restore = self.index.original_target
        self.assertEqual(restore("/api/index?keystat_path=me"), "/v1/me")
        self.assertEqual(restore("/api/index?keystat_path=boards%2Fglobal&week=2026-W50&mode=all"),
                         "/v1/boards/global?week=2026-W50&mode=all")
        self.assertEqual(restore("/api/index?week=2026-W50&mode=all&keystat_path=boards/global"),
                         "/v1/boards/global?week=2026-W50&mode=all")
        self.assertEqual(restore("/api/index?a=%2F&b=x%20y&keystat_path=days%2F2026-12-07"), "/v1/days/2026-12-07?a=%2F&b=x%20y")
        self.assertEqual(restore("/v1/me?x=1"), "/v1/me?x=1")
        # As Vercel really sends it: the route's value a second time, as `path`.
        self.assertEqual(restore("/api/index?keystat_path=boards%2Fglobal&week=2026-W50&metric=speed&path=boards%2Fglobal"),
                         "/v1/boards/global?week=2026-W50&metric=speed")
        self.assertEqual(restore("/api/index?keystat_path=me&path=me"), "/v1/me")
        self.assertEqual(restore("/api/index?keystat_path=me&path=other"), "/v1/me?path=other")

    def test_without_a_database_it_says_so(self):
        self.assertEqual(self.index.service().handle("GET", "/v1/me", {}, b"")[0], 503)


if __name__ == "__main__":
    unittest.main()
