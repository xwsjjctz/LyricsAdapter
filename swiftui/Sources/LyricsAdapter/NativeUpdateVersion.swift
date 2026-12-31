// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Same validation and precedence as src/shared/pluginUpdate.ts. Keep digits as
// strings: valid identifiers aren't limited to the range of a machine integer.
struct NativeUpdateVersion: Comparable {
    private let core: [Substring]
    private let prerelease: [Substring]
    var isPrerelease: Bool { !prerelease.isEmpty }

    init?(_ value: String) {
        guard value.utf8.count <= 128, value.utf8.allSatisfy({ $0 < 128 }),
              let match = value.wholeMatch(of: #/(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/#)
        else { return nil }
        core = [match.1, match.2, match.3]
        prerelease = match.4?.split(separator: ".") ?? []
        guard !prerelease.contains(where: { $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber) })
        else { return nil }
    }

    private static func precedes(_ a: Substring, _ b: Substring) -> Bool {
        let numeric = a.allSatisfy(\.isNumber)
        if numeric != b.allSatisfy(\.isNumber) { return numeric }
        if numeric && a.count != b.count { return a.count < b.count }
        return a < b
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.core != rhs.core { return lhs.core.lexicographicallyPrecedes(rhs.core, by: precedes) }
        if lhs.isPrerelease != rhs.isPrerelease { return lhs.isPrerelease }
        return lhs.prerelease.lexicographicallyPrecedes(rhs.prerelease, by: precedes)
    }
}
