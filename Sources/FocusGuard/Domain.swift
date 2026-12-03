import Foundation

enum Domain {
    /// Turns "https://www.X.com/home?x=1" or "www.x.com" into "x.com".
    static func normalize(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var host = URL(string: s)?.host(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard host.contains(".") || host == "localhost" else { return nil }
        return host
    }

    /// True if `host` is `domain` or any subdomain of it.
    static func matches(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    static func firstMatch(_ host: String, in list: [String]) -> String? {
        list.first { matches(host, $0) }
    }

    /// Hosts the AI should never be asked about.
    static func isInternal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") { return true }
        // Bare IPv4 / IPv6
        if host.allSatisfy({ $0.isNumber || $0 == "." }) || host.contains(":") { return true }
        return false
    }
}
