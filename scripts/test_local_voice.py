"""Test the local voice boundary with a stub renderer, no model needed."""
import http.client
import json
import os
import threading
import unittest

from local_voice import VoiceServer, parse, reject_native_warnings


class LocalVoiceTests(unittest.TestCase):
    def setUp(self):
        self.rendered = []
        self.server = VoiceServer(0, self.render)
        self.worker = threading.Thread(target=self.server.serve_forever, args=(0.03,), daemon=True)
        self.worker.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.worker.join)
        self.addCleanup(self.server.shutdown)
        self.example = dict(input="Can I help?", model="kokoro", response_format="wav", voice="auto")

    def render(self, *request):
        self.rendered.append(request)
        return b"test"

    def send(self, data, path="/v1/audio/speech", **headers):
        conn = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=2)
        try:
            conn.request("POST", path, json.dumps(data), {"Content-Type": "application/json", **headers})
            response = conn.getresponse()
            self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            return response.status, response.read()
        finally:
            conn.close()

    def test_only_native_loopback_clients(self):
        for headers in [{"Host": "attacker.invalid"}, {"Origin": "http://example.net"},
                        {"Sec-Fetch-Site": "same-origin"}, {"Authorization": "not allowed"},
                        {"Content-Type": "text/plain"}, {"Transfer-Encoding": "chunked"}]:
            self.assertGreaterEqual(self.send(self.example, **headers)[0], 400)
        self.assertEqual(self.send(self.example, "/v1/anything")[0], 404)
        self.assertFalse(self.rendered)
        self.assertEqual(self.send(self.example), (200, b"test"))
        self.assertEqual(self.rendered, [("Can I help?", 0, 1.0)])

    def test_language_and_limits(self):
        request = dict(self.example, input="在这里。")
        self.assertTrue(3 <= parse(request)[1] <= 102)
        self.assertEqual(parse(dict(request, voice="102"))[1], 102)
        for delta in [dict(voice="103"), dict(voice=True), dict(speed=True), dict(speed=-1),
                      dict(speed=float("nan")), dict(input="\0"), dict(input="X"*241),
                      dict(input=" " * 8000), dict(input="\ud800"), dict(model="other"),
                      dict(response_format="mp3"), dict(voice="../../file"), dict(input="...")]:
            self.assertEqual(self.send(dict(request, **delta))[0], 400)
        self.assertFalse(self.rendered)

    def test_rejects_diagnostic_instead_of_reading_incomplete_sentence(self):
        with self.assertRaises(ValueError):
            with reject_native_warnings():
                os.write(2, b"skipped a word")
        with reject_native_warnings():
            pass


if __name__ == "__main__":
    unittest.main()
