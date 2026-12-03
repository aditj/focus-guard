import Foundation

/// Network-level blocking for every app (not just browsers) via a managed
/// section in /etc/hosts. Writing it needs an admin password, which macOS asks for.
enum HostsBlocker {
    static let begin = "# >>> FocusGuard BEGIN (managed by Focus Guard — do not edit)"
    static let end = "# <<< FocusGuard END"
    static let path = "/etc/hosts"

    /// Domains currently blocked in /etc/hosts by us.
    static func appliedDomains() -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let section = managedSection(of: text) else { return [] }
        var out: [String] = []
        for line in section where line.hasPrefix("0.0.0.0 ") {
            let host = String(line.dropFirst(8))
            if !host.hasPrefix("www.") && !host.hasPrefix("m.") && !host.hasPrefix("mobile.") && !out.contains(host) {
                out.append(host)
            }
        }
        return out
    }

    /// Replace our managed section with `domains` (empty removes it). Throws if the user cancels.
    static func apply(domains: [String]) throws {
        let current = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var lines = current.components(separatedBy: "\n")
        if let b = lines.firstIndex(of: begin), let e = lines.firstIndex(of: end), e >= b {
            lines.removeSubrange(b...e)
        }
        while lines.last == "" { lines.removeLast() }
        if !domains.isEmpty {
            lines.append("")
            lines.append(begin)
            for d in domains {
                for h in [d, "www." + d, "m." + d, "mobile." + d] {
                    lines.append("0.0.0.0 " + h)
                    lines.append(":: " + h)
                }
            }
            lines.append(end)
        }
        let newText = lines.joined(separator: "\n") + "\n"

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("focusguard-hosts")
        try newText.write(to: tmp, atomically: true, encoding: .utf8)

        let cmd = "/bin/cp \(shellQuote(tmp.path)) /etc/hosts && /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder; true"
        let src = "do shell script \"\(cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges with prompt \"Focus Guard wants to update network blocking.\""
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        try? FileManager.default.removeItem(at: tmp)
        if let err {
            throw NSError(domain: "FocusGuard", code: err[NSAppleScript.errorNumber] as? Int ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: err[NSAppleScript.errorMessage] as? String ?? "Cancelled"])
        }
    }

    private static func managedSection(of text: String) -> ArraySlice<String>? {
        let lines = text.components(separatedBy: "\n")
        guard let b = lines.firstIndex(of: begin), let e = lines.firstIndex(of: end), e > b else { return nil }
        return lines[(b + 1)..<e]
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
