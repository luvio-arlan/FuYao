// A disposable, local WebKit document with no network or form destination.
// Only synthetic fields are serialized. Never expose the password value.
import AppKit
import WebKit

func out(_ text: String) { print(text); fflush(stdout) }

@MainActor
final class Recorder: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let instance = UUID().uuidString
    let status = NSTextField(labelWithString: "Local form")
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        if let value = message.body as? String { out("FORM " + value); return }
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any],
              let snapshot = data["snapshot"] as? [String: Any], snapshot["instance"] as? String == instance,
              let json = try? JSONSerialization.data(withJSONObject: snapshot),
              let value = String(data: json, encoding: .utf8) else { return }
        status.setAccessibilityHelp(value)
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) { out("READY \(getpid()) \(instance)") }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: 38, y: 58, width: 414, height: 464),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.title = "FuYao · Form check"
let recorder = Recorder()
recorder.status.setAccessibilityIdentifier("FuYao.fixture." + recorder.instance)
recorder.status.setAccessibilityLabel("Local form")
recorder.status.frame = NSRect(x: 24, y: 3, width: 360, height: 20)
window.contentView?.addSubview(recorder.status)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
config.userContentController.add(recorder, name: "record")
let web = WKWebView(frame: NSRect(x: 0, y: 26, width: 414, height: 438), configuration: config)
web.navigationDelegate = recorder
window.contentView?.addSubview(web)
let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Form.html")
let mode = ProcessInfo.processInfo.environment["FUYAO_FORM_CASE"] ?? "original"
guard ["original", "safe", "blur", "focus", "duplicate", "hidden", "choice", "advance", "reset", "stale", "bad-receipt"].contains(mode)
else { exit(2) }
let html = try String(contentsOf: path, encoding: .utf8)
    .replacingOccurrences(of: "FIXTURE_MODE", with: mode)
    .replacingOccurrences(of: "FIXTURE_ID", with: recorder.instance)
web.loadHTMLString(html, baseURL: nil)
window.makeKeyAndOrderFront(nil)
app.activate()
DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
app.run()
