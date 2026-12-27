// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum UpgradeHandoff {
    static func report(ready: Bool) {
        guard let value = ProcessInfo.processInfo.environment["LA_HANDOFF_TOKEN"],
              let token = UUID(uuidString: value) else { return }
        let file = FileManager.default.temporaryDirectory.appending(path: "LyricsAdapter-Handoff-" + token.uuidString)
        try? Data((ready ? "ready" : "failed").utf8).write(to: file, options: .withoutOverwriting)
    }

    static func restore() throws {
        let helper = Process()
        helper.executableURL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ShipIt")
        helper.arguments = ["--recover"]
        try helper.run()
    }
}
