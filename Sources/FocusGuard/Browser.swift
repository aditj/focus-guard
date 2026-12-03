import AppKit

struct TabInfo: Equatable {
    var url: String
    var title: String
}

enum BrowserError: Error {
    case notPermitted   // user hasn't allowed Automation for this browser
    case other(String)
}

/// Reads and redirects the active tab of supported browsers via AppleScript.
/// Only ever talks to the *frontmost* browser, so it never launches anything.
struct Browser: Hashable {
    enum Family { case safari, chromium }

    let bundleID: String
    let name: String
    let family: Family

    static let supported: [Browser] = [
        Browser(bundleID: "com.apple.Safari", name: "Safari", family: .safari),
        Browser(bundleID: "com.apple.SafariTechnologyPreview", name: "Safari Preview", family: .safari),
        Browser(bundleID: "com.google.Chrome", name: "Chrome", family: .chromium),
        Browser(bundleID: "com.google.Chrome.beta", name: "Chrome Beta", family: .chromium),
        Browser(bundleID: "com.brave.Browser", name: "Brave", family: .chromium),
        Browser(bundleID: "com.microsoft.edgemac", name: "Edge", family: .chromium),
        Browser(bundleID: "company.thebrowser.Browser", name: "Arc", family: .chromium),
        Browser(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi", family: .chromium),
    ]

    static func from(bundleID: String) -> Browser? {
        supported.first { $0.bundleID == bundleID }
    }

    private var tabRef: String {
        family == .safari ? "current tab of front window" : "active tab of front window"
    }

    private var titleProp: String { family == .safari ? "name" : "title" }

    func activeTab() -> Result<TabInfo?, BrowserError> {
        let src = """
        tell application id "\(bundleID)"
            if (count of windows) = 0 then return ""
            set t to \(tabRef)
            return (URL of t) & linefeed & (\(titleProp) of t)
        end tell
        """
        switch Self.run(src) {
        case .failure(let e): return .failure(e)
        case .success(let out):
            guard let out, !out.isEmpty else { return .success(nil) }
            let parts = out.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let url = String(parts.first ?? "")
            let title = parts.count > 1 ? String(parts[1]) : ""
            return .success(TabInfo(url: url, title: title))
        }
    }

    func redirectActiveTab(to url: String) {
        let safe = url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        _ = Self.run("""
        tell application id "\(bundleID)"
            if (count of windows) > 0 then set URL of \(tabRef) to "\(safe)"
        end tell
        """)
    }

    // MARK: - AppleScript

    private static var cache: [String: NSAppleScript] = [:]

    private static func run(_ source: String) -> Result<String?, BrowserError> {
        let script: NSAppleScript
        if let cached = cache[source] {
            script = cached
        } else {
            guard let s = NSAppleScript(source: source) else { return .failure(.other("compile")) }
            cache[source] = s
            script = s
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            // -1743: not authorised to send Apple events; -1744: would need user consent
            if code == -1743 || code == -1744 { return .failure(.notPermitted) }
            return .failure(.other(err[NSAppleScript.errorMessage] as? String ?? "\(code)"))
        }
        return .success(result.stringValue)
    }
}
