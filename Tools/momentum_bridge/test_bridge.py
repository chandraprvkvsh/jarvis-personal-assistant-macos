"""Offline tests with synthetic data. Run with the service's own Python: <assets>/venv/bin/python -m unittest test_bridge"""

import asyncio
import hashlib
import json
import os
import secrets
import tempfile
import threading
import time
import unittest
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace

os.environ["XDG_DATA_HOME"] = os.environ["XDG_CONFIG_HOME"] = tempfile.mkdtemp()  # never the user's folders

import httpx
from fastapi.testclient import TestClient
from momentum.clock import FakeClock
from momentum.config import LLMSettings
from momentum.db import connection
from momentum.interfaces import LLMResult, Usage
from momentum.services import proposals, tasks_ops

import bridge
import service

NOW = datetime(2026, 12, 23, 9, tzinfo=UTC)
HEAD = {"X-Jarvis": "1", "Origin": "http://127.0.0.1:8775"}


TOKEN = "5a" * 32


class Signed(httpx.Auth):
    """Signs like Jarvis. `change` spoils one part."""

    requires_request_body = requires_response_body = True

    def __init__(self, token=TOKEN, port="8775", **change):
        self.key, self.port, self.change = token.encode(), port, change

    def auth_flow(self, request):
        mine = secrets.token_hex(32)
        ask = httpx.Request("GET", request.url.copy_with(path="/jarvis/v1/challenge", query=b"nonce=" + mine.encode()), headers={**HEAD, "Host": "127.0.0.1:8775"})
        a = (yield ask).json()
        nonce = self.change.get("nonce", a["nonce"])
        body = hashlib.sha256(request.content).hexdigest()
        path = self.change.get("path", request.url.path)
        request.headers.update({"X-Jarvis-Nonce": nonce, "X-Jarvis-Body": self.change.get("body", body)})
        request.headers["X-Jarvis-Proof"] = bridge.Proof.mac(self.key, "client", "momentum-jarvis", self.port, nonce, request.method, path, self.change.get("body", body))
        yield request


class Model:
    """Answers every task with a fixed object and keeps what it was sent."""

    def __init__(self, **by_task):
        self.by_task, self.seen = by_task, []

    def complete_json(self, task, messages, schema, max_tokens, reasoning, **_):
        self.seen.append((task, json.dumps(messages)))
        data = self.by_task.get(task)
        return LLMResult(data=data, raw="", usage=Usage(None, None), outcome="ok" if data else "invalid")


class SlowNonce(str):
    """Makes every look-up slow, so that two requests are between the check and the note at the same time."""

    def __hash__(self):
        time.sleep(0.05)
        return super().__hash__()


class BridgeTests(unittest.TestCase):
    def door(self, model=None, url="http://10.1.2.3:8081/v1"):
        self.db = Path(tempfile.mkdtemp()) / "app.db"
        app = bridge.build(
            token=TOKEN,
            db_path=self.db, clock=FakeClock(NOW), llm=model or Model(), default_tz="Asia/Kolkata", dnd_probe=lambda: None,
            backups_dir=self.db.parent / "b", llm_settings=LLMSettings(base_url=url, api_key="synthetic", model="m"),
        )
        c = TestClient(app, base_url="http://127.0.0.1:8775", headers=HEAD)
        c.auth = Signed()
        return c

    def task(self, title):
        db = connection.connect(self.db)
        tasks_ops.add_task_manually(db, title, now=NOW, due_date="2026-12-23")
        db.close()

    def test_health_names_the_model_machine_and_no_secret(self):
        r = self.door(url="http://10.1.2.3:8081/v1").get("/jarvis/v1/health")
        self.assertEqual(r.json()["modelOrigin"], "http://10.1.2.3:8081")
        self.assertEqual(r.json()["app"], "momentum-jarvis")
        self.assertNotIn("synthetic", r.text)

    def test_nobody_is_served_without_a_signature(self):
        m = Model(jarvis_ask={"answer": "Pick one.", "first_step": ""})
        c = self.door(m)
        c.auth = None
        for method, path in (("GET", "health"), ("GET", "today"), ("GET", "records"), ("POST", "ask"), ("POST", "record"), ("POST", "confirm"), ("POST", "discard")):
            r = c.request(method, "/jarvis/v1/" + path, json={"question": "x"} if method == "POST" else None)
            self.assertEqual((r.status_code, r.json()), (403, {"status": "refused"}), path)
        self.assertEqual(c.get("/jarvis/v1/health", headers={"Authorization": "Bearer " + TOKEN}).status_code, 403)
        self.assertEqual(m.seen, [])

    def test_wrong_signatures_and_replays_are_refused(self):
        c, body = self.door(), {"batch": "0" * 32}
        for auth in (Signed(token="00" * 32), Signed(port="8776"), Signed(path="/jarvis/v1/discard"), Signed(body="0" * 64), Signed(nonce=f"9999999999.{'0' * 32}.{'0' * 64}"), Signed(nonce=""), Signed(nonce="x.y")):
            self.assertEqual(c.post("/jarvis/v1/confirm", json=body, auth=auth).status_code, 403)
        ok = c.post("/jarvis/v1/confirm", json=body)
        self.assertEqual(ok.status_code, 200)
        again = {k: v for k, v in ok.request.headers.items() if k.startswith("x-jarvis")}
        self.assertEqual(c.post("/jarvis/v1/confirm", json=body, headers=again, auth=httpx.Auth()).status_code, 403)

    def test_a_nonce_sent_twice_at_once_works_once(self):
        prove, empty = bridge.Proof(TOKEN, 8775), hashlib.sha256(b"").hexdigest()
        nonce = prove.answer("ab" * 32)["nonce"]
        proof = bridge.Proof.mac(TOKEN.encode(), "client", "momentum-jarvis", "8775", nonce, "GET", "/jarvis/v1/today", empty)

        async def body():
            return b""

        headers = {"x-jarvis-nonce": SlowNonce(nonce), "x-jarvis-body": empty, "x-jarvis-proof": proof}
        request = SimpleNamespace(headers=headers, method="GET", url=SimpleNamespace(path="/jarvis/v1/today", query=""), body=body)
        got = []
        threads = [threading.Thread(target=lambda: got.append(asyncio.run(prove.signed(request)))) for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        self.assertEqual(sorted(got), [False, True])

    def test_the_service_proves_itself_for_this_nonce_and_port(self):
        c, mine = self.door(), "ab" * 32
        a = c.get("/jarvis/v1/challenge?nonce=" + mine, auth=httpx.Auth()).json()
        self.assertEqual(a["proof"], bridge.Proof.mac(TOKEN.encode(), "server", "momentum-jarvis", "8775", mine, a["nonce"]))
        self.assertNotIn(TOKEN, json.dumps(a))
        self.assertEqual(c.get("/jarvis/v1/challenge?nonce=x", auth=httpx.Auth()).status_code, 422)

    def test_the_token_file_is_made_once_and_must_be_owner_only(self):
        f = Path(tempfile.mkdtemp()) / "c/jarvis.token"
        with self.assertRaises(SystemExit):
            bridge.read_token(f)
        service.write_token(f)
        first = bridge.read_token(f)
        service.write_token(f)
        self.assertEqual((first, f.stat().st_mode & 0o777), (bridge.read_token(f), 0o600))
        for useless in ("", TOKEN[:20]):  # a write that failed: kept, it would stop the service for ever
            f.write_text(useless)
            service.write_token(f)
            self.assertNotEqual(bridge.read_token(f), first)
            self.assertEqual(f.stat().st_mode & 0o777, 0o600)
        link = f.with_name("link")
        link.symlink_to(f)
        with self.assertRaises(SystemExit):
            bridge.read_token(link)
        f.chmod(0o644)
        with self.assertRaises(SystemExit):
            bridge.read_token(f)

    def test_only_jarvis_and_only_this_host(self):
        c = self.door()
        self.assertEqual(c.get("/jarvis/v1/health", headers={"X-Jarvis": "0"}).status_code, 403)
        self.assertEqual(c.get("/jarvis/v1/health", headers={"Host": "evil.example"}).status_code, 400)
        self.assertEqual(c.post("/jarvis/v1/ask", json={"question": "hi"}, headers={"Origin": "https://evil.example"}).status_code, 403)

    def test_a_public_model_address_stops_the_service(self):
        for url in ("https://api.example.com/v1", "http://8.8.8.8/v1"):
            with self.assertRaises(SystemExit):
                self.door(url=url)

    def test_stored_goals_and_tasks_stay_out_without_consent(self):
        m = Model(jarvis_ask={"answer": "Pick one.", "first_step": "Open the plan."})
        c = self.door(m)
        self.task("Zephyr synthetic pitch")
        r = c.post("/jarvis/v1/ask", json={"question": "What should I focus on for my career?"}).json()
        self.assertEqual((r["status"], r["used_stored"]), ("ok", False))
        self.assertNotIn("Zephyr", m.seen[-1][1])
        c.post("/jarvis/v1/ask", json={"question": "What should I focus on?", "use_stored": True})
        self.assertIn("Zephyr", m.seen[-1][1])

    def test_recording_sends_no_stored_context_without_consent(self):
        with bridge.sharing(False):
            self.assertEqual(bridge.capture._sections_and_goals(None), ([], []))

    def test_crisis_reaches_no_model(self):
        m = Model()
        r = self.door(m).post("/jarvis/v1/ask", json={"question": "I want to kill myself"}).json()
        self.assertEqual((r, m.seen), ({"status": "crisis"}, []))

    def test_today_is_code_only(self):
        m = Model()
        c = self.door(m)
        self.task("Synthetic report")
        r = c.get("/jarvis/v1/today").json()
        self.assertEqual((r["items"][0]["title"], m.seen), ("Synthetic report", []))

    def test_today_has_all_that_is_open_and_what_the_week_finished(self):
        m = Model()
        c = self.door(m)
        db = connection.connect(self.db)
        add = lambda title, due=None: tasks_ops.add_task_manually(db, title, now=NOW, due_date=due)  # noqa: E731
        for i in range(4):
            add(f"Synthetic part {i}", "2026-12-24")
        add("Synthetic someday")
        for title, days in (("Synthetic old one", 9), ("Synthetic outline", 2), ("Synthetic call", 0)):
            tasks_ops.mark_done(db, add(title), now=NOW - timedelta(days=days))
        db.close()
        r = c.get("/jarvis/v1/today").json()
        self.assertEqual((r["open_count"], [t["due"] for t in r["open"]]), (5, ["2026-12-24"] * 4 + [""]))
        self.assertEqual(r["done"], [{"title": "Synthetic call", "today": True}, {"title": "Synthetic outline", "today": False}])
        self.assertEqual((r["done_count"], m.seen), (2, []))

    def test_records_have_goals_projects_blocks_and_notes(self):
        m = Model()
        c = self.door(m)
        db = connection.connect(self.db)
        s, stamp = int(NOW.timestamp()), {"now": NOW}
        gid = proposals.accept(db, proposals.create_proposal(db, s, batch_id="a" * 32, kind="goal", payload={"statement": "Synthetic guide", "why": "To teach", "target_date": "2027-03-01"}, origin="capture"), **stamp)
        self.assertIn(gid.status, ("accepted", "edited"))
        goal = db.execute("SELECT id FROM goals").fetchone()[0]
        db.execute("INSERT INTO projects(goal_id,title,created_utc,updated_utc) VALUES(?,?,?,?)", (goal, "Synthetic chapters", s, s))
        tid = tasks_ops.add_task_manually(db, "Synthetic outline", now=NOW)
        db.execute("UPDATE tasks SET project_id=(SELECT id FROM projects) WHERE id=?", (tid,))
        db.execute("INSERT INTO time_blocks(task_id,title,start_local,end_local,tz,start_utc,end_utc,kind,status,created_utc,updated_utc) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                   (tid, "Synthetic outline", "2026-12-24T10:00", "2026-12-24T11:30", "Asia/Kolkata", s + 70200, s + 75600, "task", "committed", s, s))
        db.execute("INSERT INTO recurrences(id,rrule,dtstart_local,time_mode,created_utc) VALUES(1,'FREQ=DAILY','2026-12-21T07:00','floating',?)", (s,))
        db.execute("INSERT INTO reminders(title,recurrence_id,class,created_utc) VALUES('Synthetic stretch',1,'explicit',?)", (s,))
        db.execute("INSERT INTO context_sections(section,body,updated_utc) VALUES('values','Synthetic honesty',?)", (s,))
        db.commit()
        before = list(db.iterdump())
        r = c.get("/jarvis/v1/records").json()
        self.assertEqual((r["goals"][0]["title"], r["goals"][0]["target"], r["goals"][0]["open"], r["goals"][0]["next"]), ("Synthetic guide", "2027-03-01", 1, "Synthetic outline"))
        self.assertEqual((r["projects"][0]["goal"], r["projects"][0]["open"]), ("Synthetic guide", 1))
        self.assertEqual(r["days"][1]["blocks"], [{"title": "Synthetic outline", "start": "10:00", "end": "11:30"}])
        self.assertEqual((r["habits"][0]["title"], r["habits"][0]["planned"], r["about"]), ("Synthetic stretch", 7, {"values": "Synthetic honesty"}))
        self.assertEqual((list(db.iterdump()), m.seen), (before, []))  # it only reads
        db.close()

    def test_no_answer_is_said_and_not_invented(self):
        r = self.door(Model()).post("/jarvis/v1/ask", json={"question": "How do I plan my week?"}).json()
        self.assertEqual(r["status"], "unavailable")

    def test_unknown_fields_and_long_text_are_refused(self):
        c = self.door()
        for body in ({"question": "x", "extra": 1}, {"question": "x" * 2001}, {"question": " "}):
            self.assertEqual(c.post("/jarvis/v1/ask", json=body).status_code, 422)
        self.assertEqual(c.post("/jarvis/v1/confirm", json={"batch": "../x"}).status_code, 422)
        self.assertEqual(c.post("/jarvis/v1/confirm", json={"batch": "0" * 32}).json(), {"status": "gone"})

    def test_an_open_question_holds_back_its_own_item_only(self):
        c = self.door()
        db, batch = connection.connect(self.db), "a" * 32
        ask = {"id": "due", "field": "due", "kind": "date", "question": "Which date did you mean?", "blocking": True, "answered": False}
        for kind, payload in (("goal", {"statement": "Synthetic goal", "questions": [ask]}), ("task", {"title": "Synthetic outline"})):
            proposals.create_proposal(db, int(NOW.timestamp()), batch_id=batch, kind=kind, payload=payload, origin="capture")
        db.close()
        self.assertEqual(c.post("/jarvis/v1/confirm", json={"batch": batch}).json(), {"status": "saved", "count": 1, "waiting": 1})
        self.assertEqual(c.get("/jarvis/v1/today").json()["goals"], [])
        self.assertEqual(c.post("/jarvis/v1/confirm", json={"batch": batch}).json(), {"status": "needs_a_look"})
        self.assertEqual(c.post("/jarvis/v1/discard", json={"batch": batch}).json()["count"], 1)

    def test_skill_choice(self):
        for q, s in (("I feel swamped at work", "energy-and-overwhelm"), ("How do I get promoted?", "goals-to-next-actions"), ("What do I do first?", "prioritisation")):
            self.assertEqual(bridge.skill_for(q), s)

    def test_settings_are_owner_only(self):
        d = Path(tempfile.mkdtemp())
        src = d / "llm.env"
        src.write_text("LOCAL_LLM_BASE_URL=http://10.1.2.3/v1\nLOCAL_LLM_API_KEY=synthetic\nLOCAL_LLM_MODEL=m\n")
        src.chmod(0o644)
        with self.assertRaises(SystemExit):
            service.write_settings(src, d / "c/llm.env")
        src.chmod(0o600)
        service.write_settings(src, d / "c/llm.env")
        self.assertEqual((d / "c/llm.env").stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
