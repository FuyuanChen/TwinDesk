"""Check reporting and process cleanup without Swift, system input or networking."""
from contextlib import redirect_stdout
import errno
import io
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from pair import loopback_port
from runner import Run


class PortTests(unittest.TestCase):
    def test_checks_both_transports_before_starting(self):
        with patch("pair.secrets.randbelow", side_effect=[1, 2, 3]), patch("pair.socket.socket") as create:
            bind = create.return_value.__enter__.return_value.bind
            busy = OSError(errno.EADDRINUSE, "busy")
            bind.side_effect = [busy, None, busy, None, None]
            self.assertEqual(loopback_port(), 21003)
            self.assertEqual([call.args[0] for call in bind.call_args_list],
                             [("127.0.0.1", p) for p in (21001, 21002, 21002, 21003, 21003)])

    def test_permission_errors_are_not_retried(self):
        with patch("pair.socket.socket") as create:
            bind = create.return_value.__enter__.return_value.bind
            bind.side_effect = PermissionError(errno.EACCES, "denied")
            with self.assertRaises(PermissionError):
                loopback_port()
            self.assertEqual(bind.call_count, 1)


class RunnerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        args = SimpleNamespace(profile="quick", seed=1, timeout=1, minutes=1, no_force=False)
        self.runlab = Run(args, self.root, self.root)
        quiet = redirect_stdout(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)

    def check(self, code):
        return self.runlab.check("fixture", "测试", [sys.executable, "-c", code])

    def test_labels_and_metrics(self):
        self.assertTrue(self.check('print("PASS: <label>\\nSKIP: no adapter\\nMETRIC cycles 7 rounds")'))
        self.assertEqual(self.runlab.finish(), 0)
        data = json.loads((self.root / "report.json").read_text())
        self.assertEqual(data["summary"]["SKIP"], 1)
        self.assertGreater(data["summary"]["UNVERIFIED"], 0)
        self.assertEqual(data["results"][0]["metrics"][0]["value"], 7)
        self.assertIn("&lt;label&gt;", (self.root / "report.html").read_text())

    def test_skipped(self):
        self.assertFalse(self.check('print("SKIP: missing"); raise SystemExit(77)'))
        self.assertEqual(self.runlab.finish(), 77)

    def test_implicit_failure_and_redaction(self):
        self.assertFalse(self.check('print("no raw output\\nFAIL: 案例123456 at /Users/example/project")'))
        self.assertEqual(self.runlab.finish(), 1)
        for suffix in ("json", "html"):
            content = (self.root / ("report." + suffix)).read_text()
            for value in ("123456", "/Users/", "no raw output"):
                self.assertNotIn(value, content)

    def test_timeout(self):
        self.assertFalse(self.check('import time; time.sleep(20)'))
        self.assertEqual(self.runlab.results[0]["status"], "TIMEOUT")
        self.assertEqual(self.runlab.finish(), 1)


if __name__ == "__main__":
    unittest.main()
