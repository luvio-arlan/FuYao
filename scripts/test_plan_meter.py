"""Loopback request accounting, without logging request or response content."""
from http.client import HTTPConnection
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from probe_loop import ROOT


class MeterTests(unittest.TestCase):
    def test_scripted_counterexamples_change_one_decision_at_a_time(self):
        from probe_loop import model_plan
        data = {k: model_plan(k, 120) for k in
                ["batch", "split", "false_finish", "title_only", "wrong_title", "overlong", "duplicate"]}
        edit, save = data["batch"][0]["args"]["steps"]
        for items in data.values():
            self.assertTrue(all(i["think"] == .12 for i in items))
            self.assertEqual(items[-1], data["false_finish"][0])
        self.assertEqual([i["args"]["steps"] for i in data["split"][:-1]], [[edit], [save]])
        self.assertEqual(data["title_only"][0]["args"]["steps"], [edit])
        self.assertEqual(data["wrong_title"][0]["args"]["steps"], [dict(edit, text="南岸")])
        self.assertEqual(data["overlong"][0]["args"]["steps"], [edit, save, edit, save])
        self.assertEqual(data["duplicate"][0]["args"]["steps"], [edit, save, save])
        self.assertEqual(len(data["false_finish"]), 1)

    def test_counter_observes_extra_requests_without_persisting_values(self):
        with tempfile.TemporaryDirectory() as td:
            script = Path(td) / "plan.json"
            script.write_text('[{"say":"PRIVATE","think":0}]', encoding="utf-8")
            with subprocess.Popen([sys.executable, str(ROOT / "scripts/fake_model.py"),
                                   str(script), "0", "0", "--count"], stdout=subprocess.PIPE, text=True) as server:
                try:
                    port = int(server.stdout.readline())
                    sizes = []
                    for n in range(3):
                        body = json.dumps({"messages": [{"content": "机密 PRIVATE" * (n+1)}]},
                                          ensure_ascii=False).encode()
                        sizes.append(len(body))
                        connection = HTTPConnection("127.0.0.1", port, timeout=5)
                        try:
                            connection.request("POST", "/v1/chat/completions", body=body)
                            self.assertIn(b"[DONE]", connection.getresponse().read())
                        finally:
                            connection.close()
                finally:
                    server.terminate()
                    server.wait(timeout=5)
                    meter = [json.loads(line) for line in server.stdout]
            # No content or provider-specific usage estimates, including when
            # a caller exceeds the script length and reuses the last response.
            self.assertEqual(meter, [dict(index=i, request_bytes=size, think_ms=0)
                                     for i, size in enumerate(sizes, 1)])


if __name__ == "__main__":
    unittest.main()
