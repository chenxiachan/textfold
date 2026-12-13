"""The ChatGPT bridge started for a call made to it (#166): after a restart of the computer the bridge is gone, and a
generation with it failed ("Connection refused") until the reader started it again from the provider's Edit form.
Now a call to it starts it first (where Codex has a login: no sign-in, no browser) and waits for it; without a login
it says to start it in Settings. The bridge, its start and the call are stood in for: nothing runs, nothing is sent.

Run from the repo root:
    python3 -m unittest tests.test_bridge_wake
"""
import threading
import time
import unittest
from unittest import mock

from textfold import bridges, llm

SPEC = {"id": "gpt-5.5", "kind": "api", "protocol": "openai", "base": "http://127.0.0.1:10531/v1", "api_key": "none",
        "provider": "ChatGPT (local bridge)", "model": "gpt-5.5", "effort": None}


class Bridge:
    """The bridge as the status sees it: running or not, and a start that brings it up after `after` probes (or fails)."""

    def __init__(self, running=False, after=2, error=None):
        self.running, self.after, self.error, self.starts, self.probes = running, after, error, 0, 0

    def status(self, fresh=False, strict=False):
        if self.starts and not self.running and not self.error:
            self.probes += 1
            self.running = self.probes >= self.after
        st = {"running": self.running, "models": ["gpt-5.5"]} if self.running else {"running": False, "node": True, "codexLogin": True}
        if self.starts and self.error and not self.running:
            st["error"] = self.error
        return st

    def start(self):
        self.starts += 1
        return self.status(fresh=True)


class Wake(unittest.TestCase):
    def setUp(self):
        p = mock.patch.object(bridges.time, "sleep")   # (the wait between probes)
        p.start()
        self.addCleanup(p.stop)

    def wake(self, bridge, login=True, **kw):
        with mock.patch.object(bridges, "bridge_status", side_effect=bridge.status), \
                mock.patch.object(bridges, "_listening", side_effect=lambda: bridge.running), \
                mock.patch.object(bridges, "bridge_start", side_effect=bridge.start), \
                mock.patch.object(bridges, "codex_login", return_value=login):
            return bridges.wake(**kw)

    def test_running_left_alone(self):
        b = Bridge(running=True)
        self.wake(b)
        self.assertEqual(b.starts, 0)

    def test_not_running_started_and_waited_for(self):
        b = Bridge(after=3)
        self.wake(b)
        self.assertEqual((b.starts, b.running), (1, True))

    def test_ended_since_the_status_was_kept(self):
        # the status kept a few seconds still says running; nothing listens at its port: started all the same
        b = Bridge(after=2)
        kept = lambda fresh=False, strict=False: {"running": True, "models": ["gpt-5.5"]} if not fresh else b.status(fresh)
        with mock.patch.object(bridges, "bridge_status", side_effect=kept), \
                mock.patch.object(bridges, "_listening", return_value=False), \
                mock.patch.object(bridges, "bridge_start", side_effect=b.start), \
                mock.patch.object(bridges, "codex_login", return_value=True):
            bridges.wake()
        self.assertEqual((b.starts, b.running), (1, True))

    def test_without_a_codex_login_it_says_where_to_start_it(self):
        b = Bridge()
        with self.assertRaisesRegex(RuntimeError, "start it in Settings"):
            self.wake(b, login=False)
        self.assertEqual(b.starts, 0)   # (its sign-in would open a browser: the reader's to ask for)

    def test_a_start_that_fails_says_why(self):
        with self.assertRaisesRegex(RuntimeError, "did not start: No auth file"):
            self.wake(Bridge(error="No auth file was found."))

    def test_a_start_that_never_answers_ends(self):
        with self.assertRaisesRegex(RuntimeError, "within 0.2 seconds"):
            self.wake(Bridge(after=10 ** 6), wait=0.2)

    def test_stopped_while_it_starts(self):
        stop = threading.Event()
        stop.set()
        with self.assertRaises(llm.Stopped):
            self.wake(Bridge(after=10 ** 6), stop=stop)

    def test_calls_at_once_start_it_once(self):
        b, lock, errors = Bridge(after=5), threading.Lock(), []

        def status(fresh=False, strict=False):
            with lock:
                return Bridge.status(b, fresh, strict)

        def one():
            try:
                bridges.wake()
            except Exception as e:   # pragma: no cover (said below)
                errors.append(e)

        with mock.patch.object(bridges, "bridge_status", side_effect=status), \
                mock.patch.object(bridges, "_listening", side_effect=lambda: b.running), \
                mock.patch.object(bridges, "bridge_start", side_effect=b.start), \
                mock.patch.object(bridges, "codex_login", return_value=True):
            ts = [threading.Thread(target=one) for _ in range(4)]
            for t in ts:
                t.start()
            for t in ts:
                t.join(10)
        self.assertEqual((errors, b.starts, b.running), ([], 1, True))


class Listening(unittest.TestCase):
    def test_the_port_asked_without_a_request(self):
        import socket
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            s.listen()
            with mock.patch.object(bridges, "BRIDGE", f"http://127.0.0.1:{s.getsockname()[1]}/v1"):
                self.assertTrue(bridges._listening())
            port = s.getsockname()[1]
        with mock.patch.object(bridges, "BRIDGE", f"http://127.0.0.1:{port}/v1"):   # (closed now: nothing there)
            self.assertFalse(bridges._listening())


class Call(unittest.TestCase):
    def test_a_call_to_the_bridge_wakes_it_first(self):
        order = []
        with mock.patch.object(bridges, "wake", side_effect=lambda stop=None: order.append("wake")), \
                mock.patch("textfold.llm_openai.call", side_effect=lambda *a: order.append("call") or {"out": {}}):
            llm._once("p", {}, SPEC, 60, "s")
            llm._once("p", {}, {**SPEC, "base": "http://127.0.0.1:10531/v1/"}, 60, "s")   # (as typed by hand)
        self.assertEqual(order, ["wake", "call", "wake", "call"])

    def test_other_providers_untouched(self):
        with mock.patch.object(bridges, "wake") as w, mock.patch("textfold.llm_openai.call", return_value={"out": {}}):
            llm._once("p", {}, {**SPEC, "base": "https://openrouter.ai/api/v1"}, 60, "s")
            llm._once("p", {}, {**SPEC, "base": "http://localhost:11434/v1"}, 60, "s")
        w.assert_not_called()

    def test_the_calls_stop_reaches_the_wait(self):
        stop = threading.Event()
        with mock.patch.object(bridges, "wake") as w, mock.patch("textfold.llm_openai.call", return_value={"out": {}}), \
                llm.stoppable(stop):
            llm._once("p", {}, SPEC, 60, "s")
        self.assertIs(w.call_args.args[0], stop)


if __name__ == "__main__":
    unittest.main()
