// Real WebKit accessibility and DOM in a separate, disposable app.
// Uses a nonpersistent data store and no network or submitted form.
import AppKit
import WebKit

func out(_ text: String) { print(text); fflush(stdout) }

final class Recorder: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let value = message.body as? String else { return }
        out("FORM " + value)
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) {
        out("READY \(getpid())")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 38, y: 58, width: 380, height: 392),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "FuYao · Form check"
let recorder = Recorder()
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
config.userContentController.add(recorder, name: "record")
let web = WKWebView(frame: window.contentView!.bounds, configuration: config)
web.navigationDelegate = recorder
window.contentView = web
web.loadHTMLString("""
<!doctype html>
<html lang="en"><meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'none'">
<style>
:root{color-scheme:light dark;font:14px system-ui}body{margin:20px 24px}label,input,textarea{display:block}
input,textarea{box-sizing:border-box;width:100%;border:1px solid #8888;background:transparent;
padding:7px 10px;border-radius:7px;margin:4px 0 10px;font:inherit}
button{font:inherit;border-radius:8px;padding:4px 16px}
</style>
<label for="person">Name</label><input id="person" autocomplete="off">
<label for="email">Email</label><input id="email" type="email" autocomplete="off">
<label for="message">Message</label><textarea id="message"></textarea>
<label for="secret">Password</label><input id="secret" type="password" autocomplete="off">
<button id="send" type="button">Submit</button>
<script>
const read = id => document.getElementById(id).value;
const tell = value => webkit.messageHandlers.record.postMessage(value);
const current = () => [read("person"), read("email"), read("message"), read("secret").length].join("|");
let previous;
setInterval(() => {
  const row = current();
  if (row !== previous) { tell(row); previous = row; }
}, 40);
for (let type of ["input","change"]) {
  document.addEventListener(type, e => tell(type + " " + e.target.id));
}
document.getElementById("send").addEventListener("click", () => tell("SUBMITTED"));
</script></html>
""", baseURL: nil)
// A guide must not draw above an unrelated foreground app. Model the
// normal case of asking about the app in front of the floating panel.
window.makeKeyAndOrderFront(nil)
app.activate()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
app.run()
