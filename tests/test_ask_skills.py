"""Verify the Codex protocol boundary without calling a model."""
import contextlib
import unittest
from unittest.mock import patch

from textfold import codex_skills


class AskSkills(unittest.TestCase):
    def setUp(self):
        self.rows = [{"name": "same", "path": path, "enabled": enabled, "description": "a skill"}
                     for path, enabled in [("/first", True), ("/second", True), ("/disabled", False)]]
        self.requests = {}

        def request(number, method, params):
            self.requests[method] = params
            if method == "skills/list":
                return {"data": [{"skills": self.rows}]}
            if method == "thread/start":
                return {"thread": {"id": "thread"}}
            if method == "turn/start":
                return {"turn": {"id": "turn"}}
            self.fail(method)

        events = iter([
            {"method": "item/completed", "params": {"threadId": "thread", "turnId": "turn",
             "item": {"type": "agentMessage", "text": '{"answer":"done"}'}}},
            {"method": "turn/completed", "params": {"threadId": "thread",
             "turn": {"id": "turn", "status": "completed"}}},
        ])
        connection_patch = patch.object(codex_skills, "connection",
            return_value=contextlib.nullcontext(("/scratch", request, lambda: next(events))))
        connection_patch.start()
        self.addCleanup(connection_patch.stop)

    def ask(self, **skill):
        return codex_skills.answer({"model": "local", "skill": skill}, "question", {"type": "object"}, "reading", 10)

    def test_catalog_refresh_and_selected_path(self):
        self.assertEqual(len(codex_skills.list_enabled({})), 2)
        self.rows.append({"name": "new", "path": "/new", "enabled": True, "description": "newly installed"})
        self.assertIn("new", [s["name"] for s in codex_skills.list_enabled({})])
        self.assertTrue(self.requests["skills/list"]["forceReload"])
        self.assertEqual(self.ask(name="same", path="/second"), {"answer": "done"})
        self.assertEqual(self.requests["turn/start"]["input"][1], {"type": "skill", "name": "same", "path": "/second"})
        self.assertEqual(self.requests["thread/start"]["sandbox"], "read-only")

    def test_disabled_unknown_or_ambiguous_selection_never_starts_a_turn(self):
        for skill in [{"name": "same"}, {"name": "same", "path": "/disabled"}, {"name": "same", "path": "/other"}]:
            with self.subTest(skill=skill), self.assertRaises(ValueError):
                self.ask(**skill)
        self.assertNotIn("turn/start", self.requests)
