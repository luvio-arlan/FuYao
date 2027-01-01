#!/usr/bin/env python3
"""本机假模型：讲 OpenAI 兼容协议，按剧本逐轮回答。只用于走查界面和量我们自己的开销，不代表任何真实模型的速度。

用法：scripts/fake_model.py 剧本.json [端口] [每块间隔毫秒] [--count]
剧本是一个数组，每项是 {"say": "…"} 或 {"call": "act", "args": {…}}。
参数里的 "$按钮名" 会换成请求里最近一次出现的、含这个名字的控件编号。
"""
import json, os, re, sys, time
from threading import Lock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

script = json.load(open(sys.argv[1]))
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
gap = float(sys.argv[3]) / 1000 if len(sys.argv) > 3 else 0.012
turn = 0
count = sys.argv[4:] == ["--count"]
requests = Lock()


def bind(v, screen):
    if isinstance(v, dict):
        return {k: bind(x, screen) for k, x in v.items()}
    if isinstance(v, list):
        return [bind(x, screen) for x in v]
    if isinstance(v, str) and v.startswith("$"):
        hits = [l for l in screen.split("\n") if v[1:] in l and re.search(r"\be\d+\b", l)]
        return re.search(r"\be\d+\b", hits[-1]).group() if hits else "e0"
    return v


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body = json.dumps({"data": [{"id": "demo-model"}, {"id": "demo-model-mini"}]}).encode()
        self.send_response(200)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        global turn
        raw = self.rfile.read(int(self.headers["content-length"]))
        req = json.loads(raw)
        text = "\n".join(m["content"] if isinstance(m.get("content"), str) else "" for m in req["messages"])
        # 请求里可能有真实应用的内容，要看才记。
        if not count and os.environ.get("FAKE_LOG"):
            with open(sys.argv[1] + ".log", "a") as f:
                f.write(json.dumps(req["messages"][-1], ensure_ascii=False) + "\n")
        with requests:
            step = script[min(turn, len(script) - 1)]
            turn += 1
            index = turn
            if count:
                print(json.dumps(dict(index=index, request_bytes=len(raw),
                                      think_ms=round(step.get("think", 0.3) * 1000))), flush=True)
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()

        def emit(delta, stop=None):
            self.wfile.write(f"data: {json.dumps({'choices': [{'index': 0, 'delta': delta, 'finish_reason': stop}]}, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()
            time.sleep(gap)

        time.sleep(step.get("think", 0.3))
        try:
            for i in range(0, len(step.get("say", "")), 4):
                emit({"content": step["say"][i:i + 4]})
            if "call" in step:
                args = json.dumps(bind(step["args"], text), ensure_ascii=False)
                emit({"tool_calls": [{"index": 0, "id": f"c{index}", "type": "function", "function": {"name": step["call"], "arguments": ""}}]})
                for i in range(0, len(args), 16):
                    emit({"tool_calls": [{"index": 0, "function": {"arguments": args[i:i + 16]}}]})
            emit({}, "tool_calls" if "call" in step else "stop")
            self.wfile.write(b"data: [DONE]\n\n")
        except BrokenPipeError:
            pass


with ThreadingHTTPServer(("127.0.0.1", port), H) as server:
    print(server.server_port, flush=True)
    server.serve_forever()
