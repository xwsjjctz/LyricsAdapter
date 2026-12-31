// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import LyricsAdapter

@MainActor
private final class MemoryCredentials: WebDAVCredentialStore {
    var saved: WebDAVAccount?
    var reads = 0
    var locked = false

    func read() async throws -> WebDAVAccount {
        reads += 1
        guard let saved else { throw WebDAVError.notSaved }
        return saved
    }

    func save(_ account: WebDAVAccount) async throws {
        guard !locked else { throw WebDAVError.keychain }
        saved = account
    }

    func clear() async throws {
        guard !locked else { throw WebDAVError.keychain }
        saved = nil
    }
}

final class WebDAVSettingsTests: XCTestCase {
    @MainActor
    func testConnectReuseAndClearAreExplicitAndAllOrNothing() async {
        let store = MemoryCredentials()
        let form = WebDAVSettings(store: store, client: WebDAVClient(protocolClass: WebDAVFixture.self))
        var results: [[String]] = []
        let callback: ([WebDAVSong]) -> Void = { results.append($0.map(\.id)) }
        XCTAssertEqual(store.reads, 0)
        XCTAssertFalse(form.hasDraft)
        form.server = "https://dav.invalid/partial"
        form.username = "reader"; form.password = "p:w"
        form.start(.connect, onConnect: callback)
        await form.operation?.value
        XCTAssertTrue(results.isEmpty)
        XCTAssertNil(store.saved)
        XCTAssertEqual(form.statusMessage(for: .zhHans), WebDAVError.http(403).localizedDescription)
        XCTAssertEqual(form.statusMessage(for: .en), "Authentication failed or access denied. Check your username and password.")
        XCTAssertEqual(form.message, L10n.string("cloud.webdav.error.auth"))
        XCTAssertTrue(form.hasDraft)

        store.locked = true
        form.server = "https://dav.invalid/dav"
        form.start(.connect, onConnect: callback)
        await form.operation?.value
        XCTAssertTrue(results.isEmpty)
        XCTAssertNil(store.saved)
        store.locked = false
        form.start(.connect, onConnect: callback)
        await form.operation?.value
        XCTAssertEqual(results.map(\.count), [4])
        XCTAssertEqual(store.saved?.root.absoluteString, "https://dav.invalid/dav/")
        XCTAssertEqual(form.password, "")
        XCTAssertFalse(form.hasDraft)
        form.password = "new"
        XCTAssertTrue(form.hasDraft)
        form.password = ""
        form.server = "https://other.invalid/"
        XCTAssertTrue(form.hasDraft)
        form.start(.reconnect, onConnect: callback)
        await form.operation?.value
        XCTAssertEqual(store.reads, 1)
        XCTAssertEqual(results.map(\.count), [4, 4])
        XCTAssertEqual(results.first, results.last)
        XCTAssertEqual(form.server, "https://dav.invalid/dav/")
        XCTAssertFalse(form.hasDraft)

        store.locked = true
        form.start(.clear, onConnect: callback)
        await form.operation?.value
        XCTAssertEqual(results.count, 2)
        XCTAssertNotNil(store.saved)
        store.locked = false
        form.start(.clear, onConnect: callback)
        await form.operation?.value
        XCTAssertEqual(results.map(\.count), [4, 4, 0])
        XCTAssertNil(store.saved)
        XCTAssertTrue(form.server.isEmpty && form.username.isEmpty && form.password.isEmpty)
        XCTAssertFalse(form.hasDraft)
    }

    @MainActor
    func testCancellationDuringStreamingDoesNotPublishOrSave() async {
        let store = MemoryCredentials()
        let form = WebDAVSettings(store: store, client: WebDAVClient(protocolClass: WebDAVFixture.self))
        form.server = "https://dav.invalid/wait"
        form.username = "reader"; form.password = "p:w"
        form.start(.connect) { _ in XCTFail("Cancelled scan delivered tracks") }
        await fulfillment(of: [WebDAVFixture.waiting], timeout: 3)
        form.operation?.cancel()
        await form.operation?.value
        XCTAssertNil(store.saved)
        XCTAssertTrue(form.message.isEmpty)
        XCTAssertFalse(form.scanning)
    }
}
