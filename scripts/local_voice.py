#!/usr/bin/env python3
"""Optional local English/Mandarin Kokoro 1.1 service. See Docs/ENGINEERING.md.

The app doesn't start this process. It only sends short replies after the
user selects Local speech. No request text, filenames or audio are logged.
"""

import argparse
from contextlib import contextmanager
import io
import json
import os
import re
import wave
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


def load_model(root: Path, threads: int):
    import sherpa_onnx as ort

    def asset(name):
        file = root / name
        if not file.exists():
            raise SystemExit(f"Missing model asset: {file}")
        return str(file)

    if "," in str(root):
        raise SystemExit("Choose a model folder without a comma.")
    name = "model.int8.onnx" if (root / "model.int8.onnx").exists() else "model.onnx"
    config = ort.OfflineTtsConfig(model=ort.OfflineTtsModelConfig(
        kokoro=ort.OfflineTtsKokoroModelConfig(
            model=asset(name), voices=asset("voices.bin"), tokens=asset("tokens.txt"),
            lexicon=",".join(asset(f"lexicon-{lang}.txt") for lang in ("us-en", "zh")),
        ),
        num_threads=threads,
    ))
    if not config.validate():
        raise SystemExit("Check the sherpa-onnx Kokoro 1.1 model directory.")
    return ort.OfflineTts(config)


def parse(data):
    if not isinstance(data, dict) or data.get("model") != "kokoro" or data.get("response_format") != "wav":
        raise ValueError
    line = data.get("input")
    if (not isinstance(line, str) or not line.strip() or len(line) > 240 or "\0" in line
            or not any(char.isalnum() for char in line)):
        raise ValueError
    line.encode("utf-8")  # reject unpaired surrogate code points
    speed = data.get("speed", 1.0)
    if type(speed) not in (int, float) or not 0.7 <= speed <= 1.5:
        raise ValueError
    voice = data.get("voice", "auto")
    voices = {"af_maple": 0, "af_sol": 1, "bf_vale": 2, "zf_001": 3, "zm_009": 58}
    if voice == "auto":
        sid = 58 if re.search(r"[\u3400-\u9fff]", line) else 0
    elif isinstance(voice, str) and voice in voices:
        sid = voices[voice]
    elif isinstance(voice, str) and re.fullmatch("[0-9]{1,3}", voice) and int(voice) <= 102:
        sid = int(voice)
    else:
        raise ValueError
    return line, sid, speed


@contextmanager
def reject_native_warnings():
    """Kokoro writes skipped words to stderr. Discard these diagnostics in
    memory and let FuYao read the original with a Mac voice instead.
    Only for the single-request process below (fd redirection is global).
    """
    saved = os.dup(2)
    read, write = os.pipe()
    try:
        os.set_blocking(write, False)
        os.set_blocking(read, False)
        os.dup2(write, 2)
        yield
    finally:
        os.dup2(saved, 2)
        os.close(saved)
        os.close(write)
        try:
            warned = os.read(read, 1)
        finally:
            os.close(read)
    if warned:
        raise ValueError("Speech could be incomplete")


def synthesize(tts, line, sid, speed):
    import numpy as np

    # The English and Mandarin lexicons don't guarantee number/date
    # expansion. Never risk a missing amount, ordinal or cell coordinate.
    if any(ch.isnumeric() and not "\u3400" <= ch <= "\u9fff" for ch in line):
        raise ValueError
    with reject_native_warnings():
        audio = tts.generate(text=line, sid=sid, speed=speed)
    samples = np.asarray(audio.samples)
    rate = audio.sample_rate
    if rate != 24_000 or not 0 < len(samples) <= 60 * rate or not np.isfinite(samples).all():
        raise ValueError
    dest = io.BytesIO()
    with wave.open(dest, "wb") as writer:
        writer.setnchannels(1)
        writer.setsampwidth(2)
        writer.setframerate(rate)
        writer.writeframes((np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes())
    return dest.getvalue()


class VoiceHandler(BaseHTTPRequestHandler):
    timeout = 3

    def log_message(self, *args):
        pass

    def reply(self, status, data=b""):
        self.send_response(status)
        self.send_header("Content-Type", "audio/wav" if data else "text/plain")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        if data:
            self.wfile.write(data)

    def do_POST(self):
        headers = self.headers
        host = f"127.0.0.1:{self.server.server_port}"
        if (headers.get_all("Host") != [host] or "Origin" in headers or "Sec-Fetch-Site" in headers
                or "Authorization" in headers):
            return self.reply(403)
        if self.path != "/v1/audio/speech":
            return self.reply(404)
        length = headers.get("Content-Length", "")
        if ("Transfer-Encoding" in headers or headers.get_content_type() != "application/json"
                or headers.get_all("Content-Length") != [length] or not re.fullmatch("[0-9]{1,4}", length)
                or not 0 < int(length) <= 4096):
            return self.reply(400)
        try:
            body = self.rfile.read(int(length))
            if len(body) != int(length):
                return self.reply(400)
            request = parse(json.loads(body))
        except (ValueError, RecursionError):
            return self.reply(400)
        try:
            data = self.server.render(*request)
        except Exception:
            return self.reply(422)
        self.reply(200, data)


class VoiceServer(HTTPServer):
    """Serialize inference and cap the queue. This server belongs on loopback."""
    request_queue_size = 3

    def __init__(self, port, render):
        super().__init__(("127.0.0.1", port), VoiceHandler)
        self.render = render

    def handle_error(self, request, client_address):
        pass  # Cancellations may close the socket while synthesizing.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    parser.add_argument("--port", type=int, default=8880)
    parser.add_argument("--threads", type=int, choices=range(1, 9), default=2)
    args = parser.parse_args()
    tts = load_model(args.model_dir.resolve(), args.threads)
    with VoiceServer(args.port, lambda *request: synthesize(tts, *request)) as server:
        print(f"FuYao voice ready at http://127.0.0.1:{server.server_port}/v1", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
