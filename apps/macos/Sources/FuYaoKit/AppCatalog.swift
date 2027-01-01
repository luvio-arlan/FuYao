import AppKit

public struct InstalledApp: Sendable, Equatable, Identifiable {
    public let id: String
    public let url: URL
    public let name: String
    public let names: [String]
}

/// 本机已装应用的词表。中英文名都收，来自各应用自带的本地化信息。
public enum AppCatalog {
    public static func scan() -> [InstalledApp] {
        let fm = FileManager.default
        var roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"].map { URL(filePath: $0) }
        roots.append(fm.homeDirectoryForCurrentUser.appending(path: "Applications"))
        roots.append(URL(filePath: "/System/Library/CoreServices/Applications"))
        var urls = roots.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }
        urls.append(URL(filePath: "/System/Library/CoreServices/Finder.app"))
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { urls.append(safari) }
        var seen = Set<String>()
        return urls.compactMap { url in
            guard let b = Bundle(url: url), let id = b.bundleIdentifier, seen.insert(id).inserted else { return nil }
            let file = url.deletingPathExtension().lastPathComponent
            var names = zhNames(b)
            let shown = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            names += [shown, file, b.infoDictionary?["CFBundleDisplayName"] as? String, b.infoDictionary?["CFBundleName"] as? String].compactMap { $0 }
            names += extra[id] ?? []
            var uniq: [String] = []
            for n in names where n.count >= 2 && !uniq.contains(n) { uniq.append(n) }
            guard let first = uniq.first else { return nil }
            return InstalledApp(id: id, url: url, name: first, names: uniq)
        }
    }

    /// 口语里常用、但应用自己没声明的叫法。
    private static let extra: [String: [String]] = [
        "com.google.Chrome": ["Chrome", "谷歌浏览器"],
        "com.apple.Safari": ["Safari", "Safari浏览器"],
        "com.apple.systempreferences": ["系统设置", "设置"],
        "com.apple.iCal": ["日历"],
        "com.apple.Notes": ["备忘录"],
        "com.apple.reminders": ["提醒事项"],
        "com.apple.finder": ["访达"],
        "com.apple.calculator": ["计算器"],
        "com.microsoft.VSCode": ["VS Code", "VSCode"],
    ]

    private static func zhNames(_ b: Bundle) -> [String] {
        guard let res = b.resourceURL else { return [] }
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        if let table = NSDictionary(contentsOf: res.appending(path: "InfoPlist.loctable")) as? [String: Any] {
            for l in ["zh_CN", "zh-Hans", "zh_Hans"] {
                if let d = table[l] as? [String: Any] { return keys.compactMap { d[$0] as? String } }
            }
        }
        for l in ["zh_CN", "zh-Hans", "zh_Hans"] {
            let u = res.appending(path: "\(l).lproj/InfoPlist.strings")
            if let d = NSDictionary(contentsOf: u) as? [String: Any] { return keys.compactMap { d[$0] as? String } }
        }
        return []
    }
}
