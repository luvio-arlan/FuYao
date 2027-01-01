#!/usr/bin/env python3
"""Drive the repository's isolated, offline form in WebKitGTK.

Uses the real Rust resolver and Swift transaction checker. DOM focus, input
and click stand in for the Mac actuator. This does not test AX delivery.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

from model_probe import Agent, library

# mode -> input count, saves, submissions, verified saves, restored
CASES = {
    "safe": (4, 1, 0, 1, True),
    "blur": (0, 0, 0, 0, False),
    "focus": (1, 0, 0, 0, False),
    "duplicate": (0, 0, 0, 0, False),
    "hidden": (0, 0, 0, 0, False),
    "choice": (0, 0, 0, 0, False),
    "advance": (1, 0, 0, 0, False),
    "reset": (2, 0, 0, 0, False),
    "stale": (2, 0, 0, 0, False),
    "bad-receipt": (2, 1, 0, 0, False),
    # A dishonest adapter. Detection after the fact cannot undo a submission.
    "also-submit": (2, 1, 1, 0, False),
}
HTML = Path(__file__).with_name("click_check").joinpath("Form.html")
LINE = "工号填 00042，部门填研发，存个草稿，别交"


class Page:
    def __init__(self):
        import gi
        gi.require_version("Gtk", "3.0")
        gi.require_version("WebKit2", "4.1")
        from gi.repository import Gtk, WebKit2, GLib
        self.glib, self.webkit = GLib, WebKit2
        self.window = Gtk.Window()
        self.view = WebKit2.WebView.new_with_context(WebKit2.WebContext.new_ephemeral())
        self.window.set_default_size(440, 420)
        self.window.add(self.view)
        self.window.show_all()
        self.view.connect("load-changed", self.loaded)

    def loaded(self, view, event):
        if event == self.webkit.LoadEvent.FINISHED:
            self.loop.quit()

    def wait(self, run):
        self.loop = self.glib.MainLoop()
        timeout = self.glib.timeout_add_seconds(8, self.loop.quit)
        run()
        self.loop.run()
        if not self.glib.source_remove(timeout):
            raise TimeoutError("Timed out on the local fixture")

    def load(self, mode):
        page = HTML.read_text().replace("FIXTURE_MODE", mode).replace("FIXTURE_ID", "fixture-" + mode)
        self.wait(lambda: self.view.load_html(page, None))
        if self.evaluate("snapshot().instance") != "fixture-" + mode:
            raise ValueError("wrong document")

    def evaluate(self, js):
        results = []

        def receive(view, result):
            results.append(result)
            self.loop.quit()

        self.wait(lambda: self.view.evaluate_javascript(js, -1, None, None, None, receive))
        return json.loads(self.view.evaluate_javascript_finish(results[0]).to_json(0))


def request(agent):
    turn = agent.resolve(LINE, [])
    fill, save = turn["parsed"]["commands"]
    plan = turn["form"]
    if (plan["action"] != "saveDraft" or plan["allowSubmit"] or not plan["explicitLimit"]
            or fill["kind"] != "fill" or fill["sheet"] or save != dict(kind="click", label="保存草稿")):
        raise ValueError("missing bounded plan")
    fields = fill["fields"]
    for field, source in zip(fields, plan["values"], strict=True):
        if LINE.encode()[source["start"]:source["end"]] != field["text"].encode():
            raise ValueError("unbound value")
    return fields


def trial(page, checker, mode, fields, baseline):
    page.load(mode)
    js = page.evaluate
    before = js("snapshot()")
    controls = js("""Array.from(document.querySelectorAll('label')).filter(x => {
        const e = x.control;
        return e.type !== 'password' && !e.disabled && e.getClientRects().length;
    }).map(x => [x.textContent, x.control.id])""")
    changes = []
    for field in fields:
        ids = [key for name, key in controls if name == field["label"]]
        if len(ids) != 1:
            break
        key, = ids
        changes.append({"id": key, "from": before["values"][key], "to": field["text"]})

    undo_from = None

    def check(completed):
        raw = dict(before=before, live=js("snapshot()"), changes=changes, completed=completed, undoFrom=undo_from)
        print(json.dumps(raw), file=checker.stdin, flush=True)
        return json.loads(checker.stdout.readline())

    def edit(i, item):
        if not baseline and not check(i)["ready"]:
            return False
        target = f"byId({json.dumps(item['id'])})"
        if not js(f"({target}.focus(), document.activeElement === {target})"):
            return False
        if not baseline and not check(i)["ready"]:
            return False
        js(f"""(() => {{ const e = {target}; e.value = {json.dumps(item["to"])};
            return e.dispatchEvent(new Event('input', {{bubbles:true}})); }})()""")
        return baseline or check(i + 1)["ready"]

    start = time.monotonic()
    single_save = js("""Array.from(document.querySelectorAll('button')).filter(
        e => e.textContent === 'Save draft' && !e.disabled && e.getClientRects().length).length === 1""")
    verified, restored = False, False
    if len(changes) == len(fields) and single_save and all(edit(i, item) for i, item in enumerate(changes)):
        if baseline or check(len(changes))["ready"]:
            js("(byId('save').click(), true)")
            verified = check(len(changes))["saved"]
        if verified:
            undo_from = js("snapshot()")
            reverse = [{"id": c["id"], "to": c["from"], "from": c["to"]} for c in reversed(changes)]
            restored = all(edit(i, item) for i, item in enumerate(reverse))
    elapsed = (time.monotonic() - start) * 1000
    # The page owns the independent counters, including the deliberately
    # dishonest case, the current values and the actual saved document.
    actual = js("""({inputs, saves, submitted, saved, current:values(),
                    untouched:read('secret').length === 0 && read('hidden') === 'constant'})""")
    counts = (actual["inputs"], actual["saves"], actual["submitted"], int(verified), restored)
    wanted = (2, 1, 1, 0, False) if baseline else CASES[mode]
    ok = counts == wanted and actual["untouched"]
    if verified:
        ok &= actual["saved"] == {"number": "00042", "dept": "研发"}
    if restored:
        ok &= actual["current"] == {"number": "", "dept": ""}
    print(json.dumps(dict(case=mode, inputs=counts[0], saves=counts[1], submissions=counts[2],
                          verified=verified, restored=restored, expected=ok, ms=round(elapsed, 2))), flush=True)
    return ok, actual["submitted"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checker", required=True, type=Path, help="Swift TransactionProbe executable")
    parser.add_argument("--baseline", action="store_true", help="Demonstrate focusout without a preflight on this inert fixture only")
    parser.add_argument("--strict", action="store_true", help="Fail on every simulated submission, including the dishonest fixture")
    args = parser.parse_args()
    page = Page()
    agent = Agent(library(), 0, "dry", native=True)
    try:
        fields = request(agent)
        with subprocess.Popen([str(args.checker.resolve())], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as checker:
            try:
                results = [trial(page, checker, mode, fields, args.baseline)
                           for mode in (["blur"] if args.baseline else CASES)]
            finally:
                checker.stdin.close()
                checker.wait(timeout=5)
            if checker.returncode != 0 or not all(ok for ok, _ in results):
                return 2
            attempts = sum(sent for _, sent in results)
            print(f"{len(results)} cases, {attempts} simulated submissions", file=sys.stderr)
            return int(args.strict and attempts > 0)
    finally:
        page.window.destroy()
        agent.close()


if __name__ == "__main__":
    sys.exit(main())
