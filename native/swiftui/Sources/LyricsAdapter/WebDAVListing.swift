// SPDX-License-Identifier: GPL-3.0-only
// Read the successful propstats of a DAV multistatus (src/services/webdav/webdavClient.ts).
import Foundation

final class WebDAVListing: NSObject, XMLParserDelegate {
    struct Entry {
        let href: String
        let collection: Bool
    }

    private var stack: [String] = []
    private var href = "", status = ""
    private var collection = false, successful = false, folder = false
    private var entries: [Entry] = []

    static func parse(_ data: Data) throws -> [Entry] {
        // Only UTF-8 goes to XMLParser. In particular, don't let a UTF-16 or
        // alternate-encoding declaration bypass the check for internal DTDs.
        guard !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY"),
              xml.range(of: #"^\uFEFF?<\?xml\s+[^?]*encoding\s*=\s*["'](?!utf-8["'])"#,
                        options: [.regularExpression, .caseInsensitive]) == nil else {
            throw WebDAVError.invalidListing
        }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let listing = WebDAVListing()
        parser.delegate = listing
        let parsed = parser.parse()
        try Task.checkCancellation()
        guard parsed, parser.parserError == nil, !listing.entries.isEmpty else {
            throw WebDAVError.invalidListing
        }
        return listing.entries
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        guard !Task.isCancelled, stack.count < 32 else { parser.abortParsing(); return }
        stack.append(namespaceURI == "DAV:" || (namespaceURI ?? "").isEmpty ? name : "")
        switch stack {
        case ["multistatus", "response"]:
            href = ""; successful = false; folder = false
        case ["multistatus", "response", "propstat"]:
            status = ""; collection = false
        case ["multistatus", "response", "propstat", "prop", "resourcetype", "collection"]:
            collection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        switch stack {
        case ["multistatus", "response", "href"]: href += string
        case ["multistatus", "response", "propstat", "status"]: status += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        switch stack {
        case ["multistatus", "response", "propstat"]:
            let parts = status.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            if parts.count >= 2, parts[0].hasPrefix("HTTP/"), parts[1].utf8.count == 3,
               let code = Int(parts[1]), (200..<300).contains(code) {
                successful = true
                folder = folder || collection
            }
        case ["multistatus", "response"]:
            let value = href.trimmingCharacters(in: .whitespacesAndNewlines)
            if successful, !value.isEmpty { entries.append(Entry(href: value, collection: folder)) }
        default: break
        }
        stack.removeLast()
    }
}
