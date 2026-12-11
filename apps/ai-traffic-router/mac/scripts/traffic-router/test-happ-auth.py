#!/usr/bin/python3
"""Проверки AI Traffic Router: пароль на внутреннем входе Happ для программ (12.11.2026).

  python3 scripts/traffic-router/test-happ-auth.py

Поддельный вход — локальный сокет, который отвечает 407, молчит или пускает.
Настройки Happ и уведомления — подставные, настоящие не трогаются.
"""
import importlib.util
import os
import socket
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


guard = load("guard", os.path.join(HERE, "guard.py"))
state = load("state", os.path.join(HERE, "app", "state.py"))
guard.LOG = os.path.join(tempfile.mkdtemp(), "guard.log")


def fake_proxy(answer):
    """Сокет на 127.0.0.1: answer — байты ответа на CONNECT; None — закрыть без ответа."""
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)

    def serve():
        while True:
            try:
                c, _ = srv.accept()
            except OSError:
                return
            c.recv(1024)
            if isinstance(answer, tuple):
                for part in answer:
                    c.sendall(part)
                    time.sleep(0.05)
            elif answer is not None:
                c.sendall(answer)
            c.close()

    threading.Thread(target=serve, daemon=True).start()
    return srv, srv.getsockname()


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    addr = s.getsockname()
    s.close()
    return addr


AUTH = b"HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic\r\n\r\n"
OK = b"HTTP/1.1 200 Connection established\r\n\r\n"


class Probe(unittest.TestCase):
    def check_both(self, addr, want):
        self.assertEqual(guard.probe(addr), want)
        self.assertEqual(state.probe(addr), want)

    def test_407_is_password(self):
        srv, addr = fake_proxy(AUTH)
        self.check_both(addr, "auth")
        srv.close()

    def test_407_split_in_two_packets_is_password(self):
        srv, addr = fake_proxy((b"HTTP/1.1 40", b"7 Proxy Authentication Required\r\n\r\n"))
        self.check_both(addr, "auth")
        srv.close()

    def test_200_with_split_headers_reads_all_headers(self):
        srv, addr = fake_proxy((b"HTTP/1.1 200 Connection established\r\n", b"Proxy-Agent: Happ\r\n\r\n"))
        self.check_both(addr, "tls")   # не «нет ответа»: заголовки дочитаны, дальше честный TLS
        srv.close()

    def test_slow_drip_is_cut_at_four_seconds(self):
        drip = tuple([b"H"] * 200)
        srv, addr = fake_proxy(drip)
        t0 = time.monotonic()
        self.assertEqual(guard.probe(addr), "noanswer")
        self.assertLess(time.monotonic() - t0, 6)
        srv.close()

    def test_closed_port_is_noanswer(self):
        self.check_both(free_port(), "noanswer")

    def test_silent_close_is_noanswer(self):
        srv, addr = fake_proxy(None)
        self.check_both(addr, "noanswer")
        srv.close()

    def test_200_then_no_tls_is_tls(self):
        srv, addr = fake_proxy(OK)
        self.check_both(addr, "tls")
        srv.close()


class Overall(unittest.TestCase):
    svc = {"old_installed": False, "installed": True, "running": True, "pf_enabled": True,
           "anchor_called": True, "rule": "block out quick to <lifeos_anthropic>",
           "tables": {"lifeos_anthropic": ["160.79.104.0/23", "2607:6bc0::/48"]}}
    cfg = {"firewall": True, "boot_gate": True}
    g = {"running": True}

    def test_password_is_bad_with_plain_text(self):
        level, text = state.overall(self.svc, self.cfg, self.g, True, "auth")
        self.assertEqual(level, "bad")
        self.assertIn("требует пароль", text)
        for word in ("прокси", "порт", "407"):
            self.assertNotIn(word, text.lower())

    def test_password_without_guard_does_not_claim_fix(self):
        for g, mode in (({"running": False}, "auto"), ({"running": True}, "auto")):
            level, text = state.overall(self.svc, self.cfg, g, True, "auth", mode)
            self.assertEqual(level, "bad")
            self.assertNotIn("я вернул", text)
            self.assertIn("не поможет", text)
        level, text = state.overall(self.svc, self.cfg, {"running": False}, True, "auth", "disable")
        self.assertNotIn("я вернул", text)
        self.assertIn("после перезапуска", text)

    def test_noanswer_is_not_called_happ_off(self):
        level, text = state.overall(self.svc, self.cfg, self.g, True, "noanswer")
        self.assertEqual(level, "warn")
        self.assertNotIn("выключен", text)

    def test_ok(self):
        self.assertEqual(state.overall(self.svc, self.cfg, self.g, True, "ok")[0], "ok")

    def test_happ_off(self):
        self.assertIn("выключен", state.overall(self.svc, self.cfg, self.g, False, "noanswer")[1])

    def test_list_shows_password_state(self):
        srv, addr = fake_proxy(AUTH)
        saved = {k: getattr(state, k) for k in ("PROXY", "default_route", "auth_status")}
        state.PROXY = addr
        state.default_route = lambda: ("utun4", "10.0.0.2")   # VPN включён — подставлено
        state.auth_status = lambda: {"mode": "disable", "ok": True, "text": "", "count": 0, "events": []}
        try:
            import io, contextlib, json
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                state.cmd_list()
            d = json.loads(buf.getvalue())
        finally:
            for k, v in saved.items():
                setattr(state, k, v)
            srv.close()
        self.assertEqual(d["happ"]["proxy_reason"], "auth")
        self.assertFalse(d["happ"]["proxy"])
        self.assertTrue(d["happ"]["up"])
        self.assertEqual(d["level"], "bad")
        self.assertIn("требует пароль", d["summary"])


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


class Keeper(unittest.TestCase):
    def setUp(self):
        self.mode = "disable"
        self.writes = 0
        self.said = []
        self.clock = Clock()

        def write():
            self.writes += 1
            self.mode = "disable"
            return True

        self.k = guard.AuthKeeper(read=lambda: self.mode, write=write,
                                  say=self.said.append, clock=self.clock)

    def step(self, dt=1.0):
        self.clock.t += dt
        self.k.tick()

    def test_disable_is_left_alone(self):
        for _ in range(5):
            self.step()
        self.assertEqual((self.writes, self.said), (0, []))

    def test_auto_is_returned_in_one_tick_and_notified_once(self):
        self.mode = "auto"
        self.step()
        self.assertEqual(self.mode, "disable")
        self.assertEqual(self.writes, 1)
        self.assertEqual(len(self.said), 1)
        self.assertIn("VPN не трогал", self.said[0])
        # Happ снова откатил через минуту — вернул, но не уведомил второй раз
        self.clock.t += 60
        self.mode = "auto"
        self.step()
        self.assertEqual((self.mode, self.writes, len(self.said)), ("disable", 2, 1))
        log = open(guard.LOG).read()
        self.assertIn("было: auto", log)

    def test_new_episode_after_quiet_period(self):
        self.mode = "auto"
        self.step()
        for _ in range(int(guard.EPISODE) + 2):
            self.step()
        self.mode = "auto"
        self.step()
        self.assertEqual(len(self.said), 2)

    def test_missing_key_is_restored(self):
        self.mode = ""
        self.step()
        self.assertEqual(self.mode, "disable")

    def test_no_happ_settings_writes_nothing(self):
        self.mode = None
        self.step()
        self.assertEqual(self.writes, 0)

    def test_failed_write_still_notifies_once(self):
        self.k.write = lambda: False
        self.mode = "auto"
        self.step()
        self.step()
        self.assertEqual(len(self.said), 1)
        self.assertIn("не удалось", self.said[0])

    def test_stubborn_auto_does_not_flood(self):
        writes = []
        self.k.read = lambda: "auto"
        self.k.write = lambda: writes.append(1) or True
        before = open(guard.LOG).read().count("\n") if os.path.exists(guard.LOG) else 0
        for _ in range(100):
            self.step()
        lines = open(guard.LOG).read().count("\n") - before
        self.assertLessEqual(len(writes), 12)
        self.assertEqual(lines, 1)
        self.assertEqual(len(self.said), 1)

    def test_rollback_after_fix_is_still_fixed_fast(self):
        self.mode = "auto"
        self.step()
        self.mode = "auto"      # Happ откатил через секунду
        self.step()
        self.assertEqual((self.mode, self.writes), ("disable", 2))

    def test_reads_at_most_once_a_second(self):
        reads = []
        self.k.read = lambda: reads.append(1) or "disable"
        for _ in range(8):
            self.step(0.25)
        self.assertEqual(len(reads), 2)


class Watch(unittest.TestCase):
    def test_password_notified_once_per_episode(self):
        said, clock = [], Clock()
        res = ["auth"]
        w = guard.ProbeWatch(check=lambda: res[0], say=said.append, clock=clock)
        self.assertEqual(w.tick(), "auth")
        for _ in range(5):
            clock.t += guard.PROBE_EVERY
            w.tick()
        self.assertEqual(len(said), 1)
        self.assertIn("перезапусти", said[0])
        res[0] = "ok"
        clock.t += guard.PROBE_EVERY
        w.tick()
        res[0] = "auth"
        clock.t += guard.PROBE_EVERY
        w.tick()
        self.assertEqual(len(said), 2)

    def test_reason_flapping_does_not_repeat_password_notice(self):
        said = []
        w = guard.ProbeWatch(check=lambda: "ok", say=said.append, clock=Clock())
        for r in ("auth", "noanswer", "auth", "tls", "auth"):
            w.tick(r)
        self.assertEqual(len(said), 1)

    def test_checks_on_schedule_only(self):
        calls, clock = [], Clock()
        w = guard.ProbeWatch(check=lambda: calls.append(1) or "ok", say=lambda t: None, clock=clock)
        for _ in range(30):
            clock.t += 1
            w.tick()
        self.assertEqual(len(calls), 1)

    def test_fresh_result_used_without_new_check(self):
        calls = []
        w = guard.ProbeWatch(check=lambda: calls.append(1) or "ok", say=lambda t: None, clock=Clock())
        self.assertEqual(w.tick("tls"), "tls")
        self.assertEqual(calls, [])


class NoPopups(unittest.TestCase):
    """Слово Влада 12.11.2026: события про пароль — только в журнал окна, без всплывающих уведомлений."""

    def test_password_events_do_not_call_notify(self):
        popups = []
        real = guard.notify
        guard.notify = lambda text: popups.append(text)
        try:
            mode = ["auto"]
            k = guard.AuthKeeper(read=lambda: mode[0], write=lambda: mode.__setitem__(0, "disable") or True,
                                 clock=Clock())
            k.tick()
            self.assertEqual(mode[0], "disable")
            w = guard.ProbeWatch(check=lambda: "auth", clock=Clock())
            w.tick()
        finally:
            guard.notify = real
        self.assertEqual(popups, [])


if __name__ == "__main__":
    unittest.main(verbosity=1)
