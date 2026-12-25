// SPDX-License-Identifier: GPL-3.0-only
// Segment identity: src/services/webdav/webdavPath.ts. Only accept Depth: 1 children.
import Foundation

enum WebDAVAddress {
    private static let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\"))
    private static let unreserved = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    // Split before decoding. A literal %2520 is not a space; an encoded separator
    // or a traversal component must never change which collection we visit.
    private static func path(_ raw: String) -> String? {
        guard raw.utf8.count <= 8192, !raw.contains("?"), !raw.contains("#") else { return nil }
        var parts: [String] = []
        for part in raw.split(separator: "/") where part != "." {
            guard let name = part.removingPercentEncoding, name != ".", name != "..",
                  name.rangeOfCharacter(from: forbidden) == nil,
                  let encoded = name.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            parts.append(encoded)
        }
        return parts.joined(separator: "/")
    }

    private static func absolute(_ raw: String) throws -> String {
        // Parse the authority separately; Foundation can re-escape existing %XX
        // when a DAV path also contains unescaped spaces or non-ASCII names.
        guard raw.utf8.count <= 8192 else { throw WebDAVError.address }
        let parts = raw.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[1].isEmpty, !parts[2].contains("%"),
              !parts[2].contains("\\"), !parts[2].hasSuffix(":"),
              var origin = URLComponents(string: "\(parts[0])//\(parts[2])"),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = origin.host?.lowercased(), !host.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              (1...65535).contains(origin.port ?? 443),
              let path = path(parts.count == 4 ? String(parts[3]) : "") else { throw WebDAVError.address }
        guard scheme == "https" || ["localhost", "127.0.0.1", "[::1]"].contains(host) else {
            throw WebDAVError.insecure
        }
        origin.scheme = scheme
        origin.host = host
        if origin.port == (scheme == "https" ? 443 : 80) { origin.port = nil }
        guard let base = origin.url else { throw WebDAVError.address }
        return base.absoluteString + "/" + path
    }

    static func root(_ input: String) throws -> URL {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = try absolute(raw)
        let directory = base.hasSuffix("/") ? base : base + "/"
        guard directory.utf8.count <= 8192, let url = URL(string: directory, encodingInvalidCharacters: false)
        else { throw WebDAVError.address }
        return url
    }

    static func child(_ href: String, in parent: URL, collection: Bool) -> URL? {
        guard !href.hasPrefix("//"), collection || !href.hasSuffix("/") else { return nil }
        let base = parent.absoluteString
        let target: String
        if href.contains("://") {
            guard let absolute = try? absolute(href) else { return nil }
            target = absolute
        } else if href.hasPrefix("/") {
            guard let path = path(href), let url = URL(string: "/" + path, relativeTo: parent) else { return nil }
            target = url.absoluteString
        } else {
            guard !href.contains(":"), let path = path(href) else { return nil }
            target = base + path
        }
        // Both URLs have canonical origins and encoded paths; base ends in "/".
        guard target.hasPrefix(base), target.utf8.count + (collection ? 1 : 0) <= 8192 else { return nil }
        let child = target.dropFirst(base.count)
        guard !child.isEmpty, !child.hasPrefix("."), !child.contains("/") else { return nil }
        return URL(string: target + (collection ? "/" : ""), encodingInvalidCharacters: false)
    }
}
