import AppKit

/// Window titles are not unique and a single AX window can be reused for
/// multiple documents. Keep the complete identity local to this process.
/// Only the ephemeral key is included in the core's disclosure envelope.
struct WindowIdentity: Equatable, Sendable {
    let pid: pid_t
    let handle: CFHashCode
    let title: String
    let document: String

    var localKey: String { "\(pid)-\(handle)-\(document.hashValue)" }

    /// Fetch the two attributes in a single AX round trip. No value is
    /// normal for a document-less app. A failed read is not an empty value.
    static func read(_ pid: pid_t, _ element: AXUIElement) -> Self? {
        guard pid > 0, !Task.isCancelled else { return nil }
        let keys = [kAXTitleAttribute, kAXDocumentAttribute] as CFArray
        var array: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &array) == .success,
              let attrs = array as? [AnyObject], attrs.count == 2 else { return nil }
        return decode(pid, handle: CFHash(element), attributes: attrs)
    }

    static func decode(_ pid: pid_t, handle: CFHashCode, attributes attrs: [AnyObject]) -> Self? {
        guard attrs.count == 2, pid > 0 else { return nil }
        func text(_ value: AnyObject) -> String? {
            if let string = value as? String { return string }
            if let url = value as? URL { return url.absoluteString }
            if value is NSNull { return "" }
            if CFGetTypeID(value) == AXValueGetTypeID() {
                var error: AXError = .failure
                guard AXValueGetValue(value as! AXValue, .axError, &error) else { return nil }
                if error == .noValue || error == .attributeUnsupported { return "" }
            }
            return nil
        }
        guard let title = text(attrs[0]), let document = text(attrs[1]) else { return nil }
        return .init(pid: pid, handle: handle, title: title, document: document)
    }
}
