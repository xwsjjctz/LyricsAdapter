// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import LyricsAdapter

private final class MockPluginURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handlerStorage: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var redirectHandlerStorage: ((URLRequest) -> (HTTPURLResponse, URLRequest)?)?

    static func setHandler(_ handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?) {
        lock.withLock { handlerStorage = handler }
    }

    static func setRedirectHandler(_ handler: ((URLRequest) -> (HTTPURLResponse, URLRequest)?)?) {
        lock.withLock { redirectHandlerStorage = handler }
    }

    private static func currentHandler() -> ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.withLock { handlerStorage }
    }

    private static func currentRedirectHandler() -> ((URLRequest) -> (HTTPURLResponse, URLRequest)?)? {
        lock.withLock { redirectHandlerStorage }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let redirect = Self.currentRedirectHandler()?(request) {
            client?.urlProtocol(self, wasRedirectedTo: redirect.1, redirectResponse: redirect.0)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class PluginJSCRuntimeTests: XCTestCase {
    private var root: URL!
    private var pluginsDir: URL { root.appending(path: "Plugins", directoryHint: .isDirectory) }
    private var secrets: InMemoryPluginSecrets!
    private var session: URLSession!
    private var runtime: PluginJSCRuntime!
    private let files = FileManager.default

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appending(path: "jsc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        secrets = InMemoryPluginSecrets()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockPluginURLProtocol.self]
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config)
        runtime = PluginJSCRuntime(
            pluginsDirectory: pluginsDir,
            secretStorage: secrets,
            urlSession: session
        )
    }

    override func tearDownWithError() throws {
        MockPluginURLProtocol.setHandler(nil)
        MockPluginURLProtocol.setRedirectHandler(nil)
        try? files.removeItem(at: root)
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func callJSON(
        pluginID: String = "fixture",
        main: String = "music.cjs",
        code: String,
        digestOverride: String? = nil,
        method: String,
        args: [Any] = [],
        timeout: TimeInterval = 5,
        on runtimeOverride: PluginJSCRuntime? = nil
    ) async throws -> Data {
        let data = Data(code.utf8)
        let target = runtimeOverride ?? runtime!
        return try await target.call(
            pluginID: pluginID,
            main: main,
            code: data,
            codeDigest: digestOverride ?? digest(data),
            method: method,
            args: args,
            timeout: timeout
        )
    }

    private static let basePluginCode = #"""
    let bootCalls = 0;
    let invokeCalls = 0;
    exports.createPlugin = (host) => {
      bootCalls += 1;
      const cookie = () => host.readSecret('cookie');
      return {
        provider: {
          id: 'fixture',
          requiresCookie() { return false; },
          getRawCookie: cookie,
          hasCookie() { return Boolean(cookie()); },
          getCoverUrl(song) {
            return 'https://cover.invalid/' + song.songmid + '.jpg';
          },
          async searchMusic(query, limit) {
            return [
              { songmid: 's1', songname: query + '-1', singer: [{ name: 'Artist A' }], interval: 180, mediaMid: 'm1' },
              { songmid: 's2', songname: query + '-2', singer: [{ name: 'Artist B' }], interval: 200 }
            ].slice(0, limit);
          },
          async getRecommendedSongs() {
            return [{ songmid: 'rec1', songname: 'Recommended', singer: [{ name: 'DJ' }], interval: 120 }];
          },
          async getMusicUrl(songmid, quality, mediaMid) {
            if (songmid === 'missing') return null;
            return {
              url: 'https://audio.invalid/' + songmid + '.' + (mediaMid || 'bin'),
              bitrate: quality === 'flac' ? '960 kbps' : '320 kbps',
              quality
            };
          },
          async getLyrics(songmid) {
            if (songmid === 'none') return null;
            return {
              lyrics: '[00:01.00]Hello 世界',
              wordLyrics: '[1000,500](1000,500,0)字',
              wordLyricsFormat: 'yrc'
            };
          },
          async getPlaylists() {
            return [{ id: 'pl1', name: 'Favorites', coverUrl: 'https://cover.invalid/pl1.jpg', songCount: 1, source: 'fixture' }];
          },
          async getPlaylistSongs(playlistId, offset, limit) {
            return [{ songmid: 'ps1', songname: playlistId, singer: [{ name: 'Singer' }], interval: 90 }].slice(0, limit || 10);
          }
        },
        async validateCookie(value) {
          return value === 'valid-cookie'
            ? { valid: true, message: 'OK' }
            : { valid: false, message: 'Invalid cookie' };
        },
        async invoke(action, args) {
          invokeCalls += 1;
          if (action === 'bootCount') return { count: bootCalls, invokeCount: invokeCalls, args };
          if (action === 'echo') return args;
          throw new Error('Unknown action: ' + action);
        },
        streamHeaders(c) {
          const headers = { 'User-Agent': 'FixtureJSC/1.0', 'Referer': 'https://music.invalid/' };
          if (c) headers['Origin'] = 'https://auth.invalid';
          return headers;
        }
      };
    };
    """#

    // MARK: - Core provider contract

    func testSearchStreamLyricsValidateAndPlaylists() async throws {
        // searchMusic + getCoverUrl enrichment + limit slicing
        let searchData = try await callJSON(code: Self.basePluginCode, method: "search", args: ["测试", 1])
        let songs = try JSONDecoder().decode([PluginSong].self, from: searchData)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].songmid, "s1")
        XCTAssertEqual(songs[0].songname, "测试-1")
        XCTAssertEqual(songs[0].mediaMid, "m1")
        XCTAssertEqual(songs[0].coverURL?.absoluteString, "https://cover.invalid/s1.jpg")

        // getMusicUrl + streamHeaders
        let streamData = try await callJSON(code: Self.basePluginCode, method: "stream", args: ["s1", "320", "m1"])
        let stream = try JSONDecoder().decode(PluginStream.self, from: streamData)
        XCTAssertEqual(stream.url.absoluteString, "https://audio.invalid/s1.m1")
        XCTAssertEqual(stream.quality, .k320)
        XCTAssertEqual(stream.bitrate, "320 kbps")
        XCTAssertEqual(stream.headers["User-Agent"], "FixtureJSC/1.0")
        XCTAssertEqual(stream.headers["Referer"], "https://music.invalid/")

        // getLyrics (with word lyrics)
        let lyricsData = try await callJSON(code: Self.basePluginCode, method: "lyrics", args: ["s1"])
        let lyricsObj = try JSONSerialization.jsonObject(with: lyricsData) as? [String: String]
        XCTAssertEqual(lyricsObj?["lyrics"], "[00:01.00]Hello 世界")
        XCTAssertEqual(lyricsObj?["wordLyricsFormat"], "yrc")

        // getLyrics (null)
        let nullLyricsData = try await callJSON(code: Self.basePluginCode, method: "lyrics", args: ["none"])
        XCTAssertEqual(String(data: nullLyricsData, encoding: .utf8), "null")

        // validateCookie
        let validCookieData = try await callJSON(code: Self.basePluginCode, method: "validateCookie", args: ["valid-cookie"])
        let validCookie = try JSONSerialization.jsonObject(with: validCookieData) as? [String: Any]
        XCTAssertEqual(validCookie?["valid"] as? Bool, true)
        XCTAssertEqual(validCookie?["message"] as? String, "OK")

        let invalidCookieData = try await callJSON(code: Self.basePluginCode, method: "validateCookie", args: ["bad"])
        let invalidCookie = try JSONSerialization.jsonObject(with: invalidCookieData) as? [String: Any]
        XCTAssertEqual(invalidCookie?["valid"] as? Bool, false)

        // getPlaylists, getPlaylistSongs, getRecommendedSongs, invoke
        let playlistsData = try await callJSON(code: Self.basePluginCode, method: "getPlaylists")
        let playlists = try JSONSerialization.jsonObject(with: playlistsData) as? [[String: Any]]
        XCTAssertEqual(playlists?.first?["id"] as? String, "pl1")

        let playlistSongsData = try await callJSON(code: Self.basePluginCode, method: "getPlaylistSongs", args: ["pl1", 0, 5])
        let playlistSongs = try JSONDecoder().decode([PluginSong].self, from: playlistSongsData)
        XCTAssertEqual(playlistSongs.first?.songmid, "ps1")
        XCTAssertEqual(playlistSongs.first?.coverURL?.absoluteString, "https://cover.invalid/ps1.jpg")

        let recData = try await callJSON(code: Self.basePluginCode, method: "getRecommendedSongs")
        let recSongs = try JSONDecoder().decode([PluginSong].self, from: recData)
        XCTAssertEqual(recSongs.first?.songmid, "rec1")
        XCTAssertEqual(recSongs.first?.coverURL?.absoluteString, "https://cover.invalid/rec1.jpg")

        let invokeData = try await callJSON(code: Self.basePluginCode, method: "invoke", args: ["echo", ["a", 42]])
        let echoed = try JSONSerialization.jsonObject(with: invokeData) as? [Any]
        XCTAssertEqual(echoed?.count, 2)
        XCTAssertEqual(echoed?.first as? String, "a")
        XCTAssertEqual(echoed?.last as? Int, 42)
    }

    // MARK: - Cookie-requiring plugins

    func testCookieRequiringPluginBehavior() async throws {
        let cookieCode = #"""
        exports.createPlugin = (host) => ({
          provider: {
            id: 'cookie-src',
            requiresCookie() { return true; },
            getRawCookie() { return host.readSecret('cookie'); },
            async searchMusic(query) {
              if (!host.readSecret('cookie')) throw new Error('Not logged in');
              return [{ songmid: 'c1', songname: query, singer: [{ name: 'VIP' }] }];
            },
            async getRecommendedSongs() { return []; },
            async getMusicUrl(songmid, quality) {
              return { url: 'https://audio.invalid/' + songmid, bitrate: '320 kbps', quality };
            },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie(cookie) {
            return { valid: cookie.includes('session='), message: cookie ? 'checked' : 'empty' };
          },
          async invoke(action) {
            return { action, loggedIn: Boolean(host.readSecret('cookie')) };
          },
          streamHeaders(cookie) {
            return cookie ? { 'User-Agent': 'VIP/1.0', 'Referer': 'https://vip.invalid/' } : {};
          }
        });
        """#

        // Missing cookie + plugin rejection -> PluginError.login
        do {
            _ = try await callJSON(pluginID: "cookie-src", code: cookieCode, method: "search", args: ["vip", 5])
            XCTFail("Expected PluginError.login when cookie is missing and plugin rejects")
        } catch {
            XCTAssertEqual(error as? PluginError, .login)
        }

        // validateCookie and invoke still work without a cookie
        let checkData = try await callJSON(pluginID: "cookie-src", code: cookieCode, method: "validateCookie", args: ["session=abc"])
        let check = try JSONSerialization.jsonObject(with: checkData) as? [String: Any]
        XCTAssertEqual(check?["valid"] as? Bool, true)

        let qrData = try await callJSON(pluginID: "cookie-src", code: cookieCode, method: "invoke", args: ["qrStart", []])
        let qr = try JSONSerialization.jsonObject(with: qrData) as? [String: Any]
        XCTAssertEqual(qr?["loggedIn"] as? Bool, false)

        // Setting cookie allows search and passes cookie to streamHeaders
        secrets.writeSecrets(pluginID: "cookie-src", entries: ["cookie": "session=abc"])
        let songsData = try await callJSON(pluginID: "cookie-src", code: cookieCode, method: "search", args: ["vip", 5])
        let songs = try JSONDecoder().decode([PluginSong].self, from: songsData)
        XCTAssertEqual(songs.first?.songmid, "c1")

        let streamData = try await callJSON(pluginID: "cookie-src", code: cookieCode, method: "stream", args: ["c1", "320"])
        let stream = try JSONDecoder().decode(PluginStream.self, from: streamData)
        XCTAssertEqual(stream.headers["User-Agent"], "VIP/1.0")
    }

    // MARK: - Buffer, Crypto, URL, Querystring, TextEncoder/Decoder

    func testBufferAndCryptoPrimitives() async throws {
        let cryptoCode = #"""
        const crypto = require('crypto');
        const { Buffer: NodeBuffer } = require('node:buffer');
        const { URL: NodeURL, URLSearchParams: NodeParams } = require('node:url');
        const qs = require('querystring');

        exports.createPlugin = () => ({
          provider: {
            id: 'crypto-src',
            requiresCookie() { return false; },
            async searchMusic() { return []; },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke() {
            const sample = 'hello 音乐!';
            const utf8Buf = Buffer.from(sample, 'utf8');
            const b64 = utf8Buf.toString('base64');
            const hex = utf8Buf.toString('hex');
            const fromB64 = Buffer.from(b64, 'base64').toString('utf8');
            const fromHex = Buffer.from(hex, 'hex').toString('utf8');
            const concated = Buffer.concat([Buffer.from('ab'), Buffer.from('cd')]).toString('utf8');
            const allocBuf = Buffer.alloc(4, 0x41);
            const firstByte = allocBuf[0];

            const md5 = crypto.createHash('md5').update('hello').digest('hex');
            const sha1 = crypto.createHash('sha1').update('hello').digest('hex');
            const sha256 = crypto.createHash('sha256').update('hel').update('lo').digest('hex');
            const sha512 = crypto.createHash('sha512').update('hello').digest('hex');
            const hmac256 = crypto.createHmac('sha256', 'secret-key').update('hello').digest('hex');

            // AES-128-CBC encrypt + decrypt roundtrip
            const key16 = Buffer.from('0123456789abcdef', 'utf8');
            const iv16 = Buffer.from('fedcba9876543210', 'utf8');
            const cipher = crypto.createCipheriv('aes-128-cbc', key16, iv16);
            const encryptedHex = cipher.update('LyricsAdapter AES-128-CBC 测试', 'utf8', 'hex') + cipher.final('hex');
            const decipher = crypto.createDecipheriv('aes-128-cbc', key16, iv16);
            const decrypted = decipher.update(encryptedHex, 'hex', 'utf8') + decipher.final('utf8');

            // AES-128-ECB roundtrip
            const ecbCipher = crypto.createCipheriv('aes-128-ecb', key16, null);
            const ecbEnc = ecbCipher.update('ecb-payload', 'utf8', 'base64') + ecbCipher.final('base64');
            const ecbDec = crypto.createDecipheriv('aes-128-ecb', key16, null);
            const ecbOut = ecbDec.update(ecbEnc, 'base64', 'utf8') + ecbDec.final('utf8');

            // AES-256-CBC roundtrip
            const key32 = Buffer.from('0123456789abcdef0123456789abcdef', 'utf8');
            const c256 = crypto.createCipheriv('aes-256-cbc', key32, iv16);
            const enc256 = Buffer.concat([c256.update('aes-256-secret'), c256.final()]);
            const d256 = crypto.createDecipheriv('aes-256-cbc', key32, iv16);
            const dec256 = Buffer.concat([d256.update(enc256), d256.final()]).toString('utf8');

            const randLen = crypto.randomBytes(24).length;
            const uuid = crypto.randomUUID();

            const url = new NodeURL('/v1/search?q=old', 'https://api.example.com');
            url.searchParams.set('q', 'new value');
            const encoded = qs.stringify({ a: '1', b: ['x', 'y'] });
            const parsed = qs.parse(encoded);
            const te = new TextEncoder();
            const td = new TextDecoder();
            const textRoundtrip = td.decode(te.encode('测试UTF8'));

            return {
              isBuf: Buffer.isBuffer(utf8Buf) && NodeBuffer === Buffer,
              b64, hex, fromB64, fromHex, concated, firstByte,
              allocText: allocBuf.toString('utf8'),
              md5, sha1, sha256, sha512, hmac256,
              encryptedNotPlain: encryptedHex !== 'LyricsAdapter AES-128-CBC 测试',
              decrypted, ecbOut, dec256,
              randLen, uuid,
              btoaVal: btoa('Hello'),
              atobVal: atob('SGVsbG8='),
              urlHref: url.href,
              paramsQ: new NodeParams('k=hello+world').get('k'),
              qsEncoded: encoded,
              qsParsedB: parsed.b,
              textRoundtrip
            };
          },
          streamHeaders() { return {}; }
        });
        """#

        let resultData = try await callJSON(pluginID: "crypto-src", code: cryptoCode, method: "invoke", args: ["run", []])
        let res = try JSONSerialization.jsonObject(with: resultData) as? [String: Any]
        XCTAssertNotNil(res)

        let sampleData = Data("hello 音乐!".utf8)
        XCTAssertEqual(res?["isBuf"] as? Bool, true)
        XCTAssertEqual(res?["b64"] as? String, sampleData.base64EncodedString())
        XCTAssertEqual(res?["hex"] as? String, sampleData.map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(res?["fromB64"] as? String, "hello 音乐!")
        XCTAssertEqual(res?["fromHex"] as? String, "hello 音乐!")
        XCTAssertEqual(res?["concated"] as? String, "abcd")
        XCTAssertEqual(res?["firstByte"] as? Int, 0x41)
        XCTAssertEqual(res?["allocText"] as? String, "AAAA")

        let helloData = Data("hello".utf8)
        let expectedMD5 = Insecure.MD5.hash(data: helloData).map { String(format: "%02x", $0) }.joined()
        let expectedSHA1 = Insecure.SHA1.hash(data: helloData).map { String(format: "%02x", $0) }.joined()
        let expectedSHA256 = SHA256.hash(data: helloData).map { String(format: "%02x", $0) }.joined()
        let expectedSHA512 = SHA512.hash(data: helloData).map { String(format: "%02x", $0) }.joined()
        let expectedHMAC = HMAC<SHA256>.authenticationCode(
            for: helloData,
            using: SymmetricKey(data: Data("secret-key".utf8))
        ).map { String(format: "%02x", $0) }.joined()

        XCTAssertEqual(res?["md5"] as? String, expectedMD5)
        XCTAssertEqual(res?["sha1"] as? String, expectedSHA1)
        XCTAssertEqual(res?["sha256"] as? String, expectedSHA256)
        XCTAssertEqual(res?["sha512"] as? String, expectedSHA512)
        XCTAssertEqual(res?["hmac256"] as? String, expectedHMAC)
        XCTAssertEqual(res?["encryptedNotPlain"] as? Bool, true)
        XCTAssertEqual(res?["decrypted"] as? String, "LyricsAdapter AES-128-CBC 测试")
        XCTAssertEqual(res?["ecbOut"] as? String, "ecb-payload")
        XCTAssertEqual(res?["dec256"] as? String, "aes-256-secret")
        XCTAssertEqual(res?["randLen"] as? Int, 24)
        XCTAssertNotNil(UUID(uuidString: (res?["uuid"] as? String) ?? ""))
        XCTAssertEqual(res?["btoaVal"] as? String, "SGVsbG8=")
        XCTAssertEqual(res?["atobVal"] as? String, "Hello")
        XCTAssertEqual(res?["urlHref"] as? String, "https://api.example.com/v1/search?q=new+value")
        XCTAssertEqual(res?["paramsQ"] as? String, "hello world")
        XCTAssertEqual(res?["qsEncoded"] as? String, "a=1&b=x&b=y")
        XCTAssertEqual(res?["qsParsedB"] as? [String], ["x", "y"])
        XCTAssertEqual(res?["textRoundtrip"] as? String, "测试UTF8")
    }

    // MARK: - Secrets & Settings persistence

    func testSecretsAndSettingsPersistenceAndPermissions() async throws {
        let storageCode = #"""
        exports.createPlugin = (host) => ({
          provider: {
            id: 'storage-src',
            requiresCookie() { return false; },
            async searchMusic() { return []; },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke(action, args) {
            if (action === 'write') {
              host.writeSecrets({ token: args[0], temp: 'remove-me' });
              host.writeSetting('region', 'CN');
              host.writeSetting('temp', 'gone');
              return { ok: true };
            }
            if (action === 'cleanup') {
              host.writeSecrets({ temp: '' });
              host.writeSetting('temp', undefined);
              return { ok: true };
            }
            return {
              token: host.readSecret('token'),
              tempSecret: host.readSecret('temp'),
              region: host.readSetting('region') ?? null,
              tempSetting: host.readSetting('temp') === undefined ? null : host.readSetting('temp')
            };
          },
          streamHeaders() { return {}; }
        });
        """#

        _ = try await callJSON(pluginID: "storage-src", code: storageCode, method: "invoke", args: ["write", ["secret-value-1"]])
        XCTAssertEqual(secrets.readSecret(pluginID: "storage-src", name: "token"), "secret-value-1")

        _ = try await callJSON(pluginID: "storage-src", code: storageCode, method: "invoke", args: ["cleanup", []])
        XCTAssertEqual(secrets.readSecret(pluginID: "storage-src", name: "temp"), "")

        // Verify .settings.json file has 0600 permissions
        let settingsFile = pluginsDir.appending(path: "storage-src/.settings.json")
        var info = stat()
        XCTAssertEqual(lstat(settingsFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        // Fresh runtime reading from the same storage persists values
        let secondRuntime = PluginJSCRuntime(
            pluginsDirectory: pluginsDir,
            secretStorage: secrets,
            urlSession: session
        )
        let readData = try await callJSON(
            pluginID: "storage-src",
            code: storageCode,
            method: "invoke",
            args: ["read", []],
            on: secondRuntime
        )
        let read = try JSONSerialization.jsonObject(with: readData) as? [String: Any]
        XCTAssertEqual(read?["token"] as? String, "secret-value-1")
        XCTAssertEqual(read?["tempSecret"] as? String, "")
        XCTAssertEqual(read?["region"] as? String, "CN")
        XCTAssertTrue(read?["tempSetting"] is NSNull)
    }

    // MARK: - fetch() via URLProtocol mock

    func testFetchWithCustomHeadersAndHTTPSOnly() async throws {
        var capturedRequest: URLRequest?
        MockPluginURLProtocol.setHandler { request in
            capturedRequest = request
            let body = try JSONSerialization.data(withJSONObject: [
                "songs": [["id": "42", "title": "Mocked Track"]]
            ])
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "X-Custom": "yes"]
            )!
            return (response, body)
        }

        let fetchCode = #"""
        exports.createPlugin = () => ({
          provider: {
            id: 'net-src',
            requiresCookie() { return false; },
            async searchMusic(query) {
              const resp = await fetch('https://api.mock.invalid/search?q=' + encodeURIComponent(query), {
                method: 'POST',
                headers: {
                  'Referer': 'https://music.mock.invalid/',
                  'User-Agent': 'MockAgent/2.0',
                  'Content-Type': 'application/json'
                },
                body: JSON.stringify({ q: query })
              });
              const data = await resp.json();
              return data.songs.map(s => ({
                songmid: s.id,
                songname: s.title + '|' + resp.status + '|' + resp.headers.get('x-custom') + '|' + resp.headers.has('content-type'),
                singer: [{ name: 'Mock' }]
              }));
            },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke(action) {
            if (action === 'insecure') {
              try {
                await fetch('http://insecure.mock.invalid/test');
                return { blocked: false };
              } catch (err) {
                return { blocked: true, message: String(err.message) };
              }
            }
            return null;
          },
          streamHeaders() { return {}; }
        });
        """#

        let searchData = try await callJSON(pluginID: "net-src", code: fetchCode, method: "search", args: ["hello", 5])
        let songs = try JSONDecoder().decode([PluginSong].self, from: searchData)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].songname, "Mocked Track|200|yes|true")
        XCTAssertEqual(capturedRequest?.httpMethod, "POST")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "Referer"), "https://music.mock.invalid/")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "User-Agent"), "MockAgent/2.0")

        // Insecure http:// blocked by default
        let insecureData = try await callJSON(pluginID: "net-src", code: fetchCode, method: "invoke", args: ["insecure", []])
        let insecure = try JSONSerialization.jsonObject(with: insecureData) as? [String: Any]
        XCTAssertEqual(insecure?["blocked"] as? Bool, true)
    }

    // MARK: - Sandbox restrictions, caching, invalidation, timeout & incompatible plugins

    func testBlockedModulesThrowError() async throws {
        for mod in ["child_process", "net", "os", "vm"] {
            let badCode = """
            require('\(mod)');
            exports.createPlugin = () => ({});
            """
            do {
                _ = try await callJSON(pluginID: "bad-\(mod.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "_", with: "-"))",
                                       code: badCode, method: "validateCookie", args: [""])
                XCTFail("Expected require('\(mod)') to fail")
            } catch {
                XCTAssertEqual(error as? PluginError, .failed)
            }
        }

        // fs / node:fs can be required at module load (for qrcode/png.js),
        // but calling any method on the stub immediately throws.
        for mod in ["fs", "node:fs"] {
            let fsCode = #"""
            const fs = require('\#(mod)');
            exports.createPlugin = () => ({
              provider: {
                id: 'fs-stub-test',
                requiresCookie() { return false; },
                async searchMusic() { return []; },
                async getRecommendedSongs() { return []; },
                async getMusicUrl() { return null; },
                async getLyrics() { return null; },
                async getPlaylists() { return []; },
                async getPlaylistSongs() { return []; }
              },
              async validateCookie() { return { valid: true }; },
              async invoke(action) {
                if (action === 'read') { fs.readFileSync('/etc/passwd'); }
                if (action === 'write') { fs.writeFileSync('/tmp/x', 'y'); }
                if (action === 'stream') { fs.createWriteStream('/tmp/x'); }
                return 'unexpected';
              },
              streamHeaders() { return {}; }
            });
            """#
            for action in ["read", "write", "stream"] {
                do {
                    _ = try await callJSON(pluginID: "fs-stub-test", code: fsCode, method: "invoke", args: [action, []])
                    XCTFail("Expected \(mod).\(action) to throw")
                } catch {
                    XCTAssertEqual(error as? PluginError, .failed)
                }
            }
        }
    }

    func testZlibAndNodeShimsRoundtrip() async throws {
        let code = #"""
        const zlib = require('zlib');
        const nodeZlib = require('node:zlib');
        const EventEmitter = require('events');
        const Stream = require('stream');
        const util = require('util');
        const assert = require('assert');
        const { Buffer: NodeBuffer, kMaxLength } = require('node:buffer');

        function CustomStream() {
          Stream.call(this);
        }
        util.inherits(CustomStream, Stream);

        exports.createPlugin = () => ({
          provider: {
            id: 'zlib-shim-src',
            requiresCookie() { return false; },
            async searchMusic() { return []; },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke() {
            assert(kMaxLength === 2147483647, 'kMaxLength mismatch');
            assert.ok(NodeBuffer === Buffer, 'Buffer identity');
            assert.strictEqual(zlib, nodeZlib, 'zlib alias');
            assert.equal(zlib.Z_FINISH, 4, 'Z_FINISH');
            assert.equal(zlib.Z_MIN_CHUNK, 64, 'Z_MIN_CHUNK');

            // Signed 32-bit BE/LE buffer methods used by pngjs CRC chunks
            const crcBuf = Buffer.alloc(4);
            crcBuf.writeInt32BE(-123456789, 0);
            assert.strictEqual(crcBuf.readInt32BE(0), -123456789);

            // Sync deflate / inflate roundtrip (UTF-8, empty, and >32KB compressible data)
            const sample = 'Hello QRC 歌词 🎵 '.repeat(3000);
            const deflated = zlib.deflateSync(Buffer.from(sample, 'utf8'), { level: 9, strategy: 3 });
            const inflated = nodeZlib.inflateSync(deflated).toString('utf8');
            const emptyRoundtrip = zlib.inflateSync(zlib.deflateSync(Buffer.alloc(0))).length;

            // Stream createDeflate + createInflate + pipe roundtrip
            const streamResult = await new Promise((resolve, reject) => {
              const deflater = zlib.createDeflate({ level: 6 });
              const inflater = zlib.createInflate();
              const chunks = [];
              deflater.on('error', reject);
              inflater.on('error', reject);
              inflater.on('data', (chunk) => chunks.push(chunk));
              inflater.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
              deflater.pipe(inflater);
              process.nextTick(() => {
                deflater.write(Buffer.from('part-1-', 'utf8'));
                deflater.end(Buffer.from('part-2-歌词', 'utf8'));
              });
            });

            // EventEmitter on/once/off/listeners
            const ee = new EventEmitter();
            let count = 0;
            const inc = (n) => { count += n; };
            ee.on('tick', inc);
            ee.once('tick', (n) => { count += n * 10; });
            ee.emit('tick', 2);
            ee.emit('tick', 3);
            ee.off('tick', inc);
            ee.emit('tick', 5);

            // Stream inheritance & util.inspect.custom & util.format
            const cs = new CustomStream();
            const isStream = cs instanceof Stream && cs instanceof EventEmitter;
            const formatted = util.format('%s=%d', 'n', 42);
            const hasCustomInspect = typeof util.inspect.custom === 'symbol';

            return {
              compressedSmaller: deflated.length < Buffer.byteLength(sample, 'utf8'),
              syncMatch: inflated === sample,
              emptyRoundtrip,
              streamResult,
              count,
              isStream,
              formatted,
              hasCustomInspect
            };
          },
          streamHeaders() { return {}; }
        });
        """#

        let resultData = try await callJSON(pluginID: "zlib-shim-src", code: code, method: "invoke", args: ["run", []])
        let res = try JSONSerialization.jsonObject(with: resultData) as? [String: Any]
        XCTAssertEqual(res?["compressedSmaller"] as? Bool, true)
        XCTAssertEqual(res?["syncMatch"] as? Bool, true)
        XCTAssertEqual(res?["emptyRoundtrip"] as? Int, 0)
        XCTAssertEqual(res?["streamResult"] as? String, "part-1-part-2-歌词")
        XCTAssertEqual(res?["count"] as? Int, 25)
        XCTAssertEqual(res?["isStream"] as? Bool, true)
        XCTAssertEqual(res?["formatted"] as? String, "n=42")
        XCTAssertEqual(res?["hasCustomInspect"] as? Bool, true)
    }

    func testFetchGetSetCookieAndManualRedirect() async throws {
        let combinedSetCookie = [
            "MUSIC_U=abc123; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly",
            "__csrf=xyz789; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "token=val==; Domain=.mock.invalid; Path=/"
        ].joined(separator: ", ")

        MockPluginURLProtocol.setRedirectHandler { request in
            guard request.url?.path == "/start" else { return nil }
            let nextURL = URL(string: "https://auth.mock.invalid/done")!
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": nextURL.absoluteString,
                    "Set-Cookie": combinedSetCookie
                ]
            )!
            return (response, URLRequest(url: nextURL))
        }

        MockPluginURLProtocol.setHandler { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/plain",
                    "Set-Cookie": combinedSetCookie
                ]
            )!
            return (response, Data("followed".utf8))
        }

        let code = #"""
        exports.createPlugin = () => ({
          provider: {
            id: 'cookie-redirect-src',
            requiresCookie() { return false; },
            async searchMusic() { return []; },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke() {
            const manual = await fetch('https://auth.mock.invalid/start', { redirect: 'manual' });
            const followed = await fetch('https://auth.mock.invalid/start');
            return {
              manualStatus: manual.status,
              manualLocation: manual.headers.get('location'),
              manualCookies: manual.headers.getSetCookie(),
              followedStatus: followed.status,
              followedBody: await followed.text(),
              followedCookies: followed.headers.getSetCookie()
            };
          },
          streamHeaders() { return {}; }
        });
        """#

        let data = try await callJSON(pluginID: "cookie-redirect-src", code: code, method: "invoke", args: ["run", []])
        let res = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let expectedCookies = [
            "MUSIC_U=abc123; Path=/; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly",
            "__csrf=xyz789; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
            "token=val==; Domain=.mock.invalid; Path=/"
        ]
        XCTAssertEqual(res?["manualStatus"] as? Int, 302)
        XCTAssertEqual(res?["manualLocation"] as? String, "https://auth.mock.invalid/done")
        XCTAssertEqual(res?["manualCookies"] as? [String], expectedCookies)
        XCTAssertEqual(res?["followedStatus"] as? Int, 200)
        XCTAssertEqual(res?["followedBody"] as? String, "followed")
        XCTAssertEqual(res?["followedCookies"] as? [String], expectedCookies)
    }

    func testRealNetEaseQRCreateSmoke() async throws {
        let pluginURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LyricsAdapterTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // swiftui
            .deletingLastPathComponent() // native
            .deletingLastPathComponent() // repo root
            .appending(path: "dist-music-plugins/netease/index.cjs")
        guard files.fileExists(atPath: pluginURL.path) else {
            throw XCTSkip("dist-music-plugins/netease/index.cjs not built")
        }
        let pluginData = try Data(contentsOf: pluginURL)
        let resultData = try await runtime.call(
            pluginID: "netease",
            main: "index.cjs",
            code: pluginData,
            codeDigest: digest(pluginData),
            method: "invoke",
            args: ["netease-qr-create", ["test-key"]],
            timeout: 10
        )
        let result = try JSONSerialization.jsonObject(with: resultData) as? [String: Any]
        XCTAssertEqual(result?["success"] as? Bool, true)
        let qrcode = try XCTUnwrap(result?["qrcode"] as? String)
        let prefix = "data:image/png;base64,"
        XCTAssertTrue(qrcode.hasPrefix(prefix), "Expected PNG data URL, got: \(qrcode.prefix(64))")
        let pngData = try XCTUnwrap(Data(base64Encoded: String(qrcode.dropFirst(prefix.count))))
        XCTAssertGreaterThan(pngData.count, 8)
        XCTAssertEqual(Array(pngData.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testRealQQQRStartSmoke() async throws {
        let pluginURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LyricsAdapterTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // swiftui
            .deletingLastPathComponent() // native
            .deletingLastPathComponent() // repo root
            .appending(path: "dist-music-plugins/qq/index.cjs")
        guard files.fileExists(atPath: pluginURL.path) else {
            throw XCTSkip("dist-music-plugins/qq/index.cjs not built")
        }

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        MockPluginURLProtocol.setHandler { request in
            let url = request.url!
            if url.path.contains("xlogin") {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/html",
                        "Set-Cookie": "pt_login_sig=sig-test; Path=/; Domain=.ptlogin2.qq.com"
                    ]
                )!
                return (response, Data("<html></html>".utf8))
            }
            if url.path.contains("ptqrshow") {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "image/png",
                        "Set-Cookie": "qrsig=qrsig-test-value; Path=/; Domain=.ptlogin2.qq.com"
                    ]
                )!
                return (response, fakePNG)
            }
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, Data())
        }

        let pluginData = try Data(contentsOf: pluginURL)
        let resultData = try await runtime.call(
            pluginID: "qq",
            main: "index.cjs",
            code: pluginData,
            codeDigest: digest(pluginData),
            method: "invoke",
            args: ["qq-login-qr-start", []],
            timeout: 10
        )
        let result = try JSONSerialization.jsonObject(with: resultData) as? [String: Any]
        let token = try XCTUnwrap(result?["token"] as? String)
        XCTAssertFalse(token.isEmpty)
        let qrcode = try XCTUnwrap(result?["qrcode"] as? String)
        XCTAssertEqual(qrcode, "data:image/png;base64,\(fakePNG.base64EncodedString())")
    }

    func testCachingAndInvalidate() async throws {
        let firstData = try await callJSON(code: Self.basePluginCode, method: "invoke", args: ["bootCount", []])
        let first = try JSONSerialization.jsonObject(with: firstData) as? [String: Any]
        XCTAssertEqual(first?["count"] as? Int, 1)
        XCTAssertEqual(first?["invokeCount"] as? Int, 1)

        // Second call reuses the cached JSContext (invokeCount increments to 2)
        let secondData = try await callJSON(code: Self.basePluginCode, method: "invoke", args: ["bootCount", []])
        let second = try JSONSerialization.jsonObject(with: secondData) as? [String: Any]
        XCTAssertEqual(second?["count"] as? Int, 1)
        XCTAssertEqual(second?["invokeCount"] as? Int, 2)

        // After invalidate, next call creates a fresh JSContext (invokeCount resets to 1)
        await runtime.invalidate(pluginID: "fixture")
        let thirdData = try await callJSON(code: Self.basePluginCode, method: "invoke", args: ["bootCount", []])
        let third = try JSONSerialization.jsonObject(with: thirdData) as? [String: Any]
        XCTAssertEqual(third?["count"] as? Int, 1)
        XCTAssertEqual(third?["invokeCount"] as? Int, 1)
    }

    func testTimeoutAndTimers() async throws {
        let timerCode = #"""
        exports.createPlugin = () => ({
          provider: {
            id: 'timer-src',
            requiresCookie() { return false; },
            async searchMusic() {
              return new Promise((resolve) => {
                const cancelled = setTimeout(() => resolve([]), 5);
                clearTimeout(cancelled);
                setTimeout(() => resolve([{ songmid: 't1', songname: 'Delayed', singer: [{ name: 'T' }] }]), 20);
              });
            },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return new Promise(() => {}); },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke() { return null; },
          streamHeaders() { return {}; }
        });
        """#

        let delayedData = try await callJSON(pluginID: "timer-src", code: timerCode, method: "search", args: ["q", 5], timeout: 2)
        let delayed = try JSONDecoder().decode([PluginSong].self, from: delayedData)
        XCTAssertEqual(delayed.first?.songmid, "t1")

        do {
            _ = try await callJSON(pluginID: "timer-src", code: timerCode, method: "stream", args: ["t1", "320"], timeout: 0.15)
            XCTFail("Expected PluginError.timeout for never-resolving Promise")
        } catch {
            XCTAssertEqual(error as? PluginError, .timeout)
        }
    }

    func testIncompatiblePluginExportsRejected() async throws {
        let noCreate = "exports.activate = () => {};"
        do {
            _ = try await callJSON(pluginID: "compat-a", code: noCreate, method: "validateCookie", args: [""])
            XCTFail("Expected PluginError.incompatible")
        } catch {
            XCTAssertEqual(error as? PluginError, .incompatible)
        }

        let wrongID = #"""
        exports.createPlugin = () => ({
          provider: {
            id: 'other-id',
            requiresCookie() { return false; },
            async searchMusic() { return []; },
            async getRecommendedSongs() { return []; },
            async getMusicUrl() { return null; },
            async getLyrics() { return null; },
            async getPlaylists() { return []; },
            async getPlaylistSongs() { return []; }
          },
          async validateCookie() { return { valid: true }; },
          async invoke() { return null; },
          streamHeaders() { return {}; }
        });
        """#
        do {
            _ = try await callJSON(pluginID: "compat-b", code: wrongID, method: "validateCookie", args: [""])
            XCTFail("Expected PluginError.incompatible for mismatched provider.id")
        } catch {
            XCTAssertEqual(error as? PluginError, .incompatible)
        }
    }

    // MARK: - Platform Plugin API (manifestVersion: 1, activate(context))

    private func makePlatformManifestData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    func testPlatformManifestParsingAndHelpers() throws {
        // supportsApi SemVer checks
        XCTAssertTrue(PluginManifest.supportsApi(version: "1.1.0", range: "^1.0.0"))
        XCTAssertTrue(PluginManifest.supportsApi(version: "1.3.0", range: "^1.1.0"))
        XCTAssertTrue(PluginManifest.supportsApi(version: "1.3.0", range: "~1.3.0"))
        XCTAssertFalse(PluginManifest.supportsApi(version: "1.3.0", range: "~1.2.0"))
        XCTAssertFalse(PluginManifest.supportsApi(version: "1.1.0", range: "^2.0.0"))
        XCTAssertFalse(PluginManifest.supportsApi(version: "0.2.0", range: "^0.1.0"))
        XCTAssertTrue(PluginManifest.supportsApi(version: "0.1.3", range: "^0.1.0"))
        XCTAssertFalse(PluginManifest.supportsApi(version: "1.1.0", range: "1.0.0"))

        // networkOrigin checks
        XCTAssertEqual(PluginManifest.networkOrigin("https://api.openai.com:443/v1/chat"), "https://api.openai.com")
        XCTAssertEqual(PluginManifest.networkOrigin("http://localhost:11434/v1"), "http://localhost:11434")
        XCTAssertEqual(PluginManifest.networkOrigin("http://127.0.0.1:1234/v1"), "http://127.0.0.1:1234")
        XCTAssertEqual(PluginManifest.networkOrigin("http://[::1]:11434/v1"), "http://[::1]:11434")
        XCTAssertEqual(PluginManifest.networkOrigin("http://localhost:80/api"), "http://localhost")
        XCTAssertNil(PluginManifest.networkOrigin("http://example.com/v1"))
        XCTAssertNil(PluginManifest.networkOrigin("https://user:pass@api.openai.com"))
        XCTAssertNil(PluginManifest.networkOrigin("ftp://api.openai.com"))

        // Real-world style LLM lyrics translation manifest
        let manifestObject: [String: Any] = [
            "manifestVersion": 1,
            "id": "llm-lyrics-translate",
            "name": "大语言模型歌词翻译",
            "version": "1.0.1",
            "main": "index.js",
            "coreApi": "^1.1.0",
            "extensionApis": ["lyrics.translation": "^1.3.0"],
            "permissions": [
                "secrets": "own",
                "network": ["https://api.openai.com"]
            ],
            "contributes": [
                "providers": [[
                    "type": "lyrics.translation",
                    "id": "llm-translator",
                    "name": "LLM 歌词翻译",
                    "languages": ["zh-CN", "en", "ja"],
                    "timeoutSeconds": 120,
                    "cacheControl": true
                ]],
                "configuration": [
                    "api-key": [
                        "title": "API Key",
                        "type": "string",
                        "default": "",
                        "format": "secret",
                        "description": "保存在系统钥匙串中"
                    ],
                    "endpoint": [
                        "title": "API 地址",
                        "type": "string",
                        "default": "http://127.0.0.1:11434/v1",
                        "format": "endpoint",
                        "description": "支持 HTTPS 或本机回环 HTTP"
                    ],
                    "model": [
                        "title": "模型",
                        "type": "string",
                        "default": "gpt-4o-mini",
                        "enum": ["gpt-4o-mini", "gpt-4.1-mini"]
                    ],
                    "max-lines": [
                        "title": "批大小",
                        "type": "number",
                        "default": 20,
                        "enum": [10, 20, 40]
                    ],
                    "keep-context": [
                        "title": "保留上下文",
                        "type": "boolean",
                        "default": true
                    ]
                ]
            ]
        ]

        let manifest = try PluginManifest.parse(makePlatformManifestData(manifestObject))
        XCTAssertTrue(manifest.isPlatform)
        XCTAssertEqual(manifest.id, "llm-lyrics-translate")
        XCTAssertEqual(manifest.main, "index.js")
        XCTAssertEqual(manifest.providerTypes, ["lyrics.translation"])
        XCTAssertEqual(manifest.networkOrigins, ["https://api.openai.com"])
        XCTAssertTrue(manifest.allowsSecrets)
        XCTAssertNil(manifest.blocked)
        XCTAssertNotNil(manifest.rawPlatformJSON)
        XCTAssertEqual(manifest.configurationFields.map(\.key), ["api-key", "endpoint", "keep-context", "max-lines", "model"])

        let apiKeyField = try XCTUnwrap(manifest.configurationFields.first(where: { $0.key == "api-key" }))
        XCTAssertEqual(apiKeyField.format, "secret")
        XCTAssertEqual(apiKeyField.defaultString, "")
        XCTAssertEqual(apiKeyField.description, "保存在系统钥匙串中")

        let endpointField = try XCTUnwrap(manifest.configurationFields.first(where: { $0.key == "endpoint" }))
        XCTAssertEqual(endpointField.format, "endpoint")
        XCTAssertEqual(endpointField.defaultString, "http://127.0.0.1:11434/v1")

        let modelField = try XCTUnwrap(manifest.configurationFields.first(where: { $0.key == "model" }))
        XCTAssertEqual(modelField.enumStrings, ["gpt-4o-mini", "gpt-4.1-mini"])

        let maxLinesField = try XCTUnwrap(manifest.configurationFields.first(where: { $0.key == "max-lines" }))
        XCTAssertEqual(maxLinesField.defaultNumber, 20)
        XCTAssertEqual(maxLinesField.enumNumbers, [10, 20, 40])

        let keepContextField = try XCTUnwrap(manifest.configurationFields.first(where: { $0.key == "keep-context" }))
        XCTAssertEqual(keepContextField.defaultBool, true)

        // Invalid platform manifests rejected
        var badVersion = manifestObject
        badVersion["manifestVersion"] = true
        XCTAssertThrowsError(try PluginManifest.parse(makePlatformManifestData(badVersion))) {
            XCTAssertEqual($0 as? PluginError, .incompatible)
        }

        var badCoreApi = manifestObject
        badCoreApi["coreApi"] = "^2.0.0"
        XCTAssertThrowsError(try PluginManifest.parse(makePlatformManifestData(badCoreApi))) {
            XCTAssertEqual($0 as? PluginError, .incompatible)
        }

        var badNetwork = manifestObject
        badNetwork["permissions"] = ["secrets": "own", "network": ["https://api.openai.com/v1"]]
        XCTAssertThrowsError(try PluginManifest.parse(makePlatformManifestData(badNetwork))) {
            XCTAssertEqual($0 as? PluginError, .invalidManifest)
        }

        var secretWithoutPerm = manifestObject
        secretWithoutPerm["permissions"] = ["network": ["https://api.openai.com"]]
        XCTAssertThrowsError(try PluginManifest.parse(makePlatformManifestData(secretWithoutPerm))) {
            XCTAssertEqual($0 as? PluginError, .invalidManifest)
        }
    }

    func testPlatformLyricsTranslationPluginActivateTranslateAndClear() async throws {
        let settings = PluginSettingsStorage(pluginsDirectory: pluginsDir)
        let manifestObject: [String: Any] = [
            "manifestVersion": 1,
            "id": "llm-translate",
            "name": "LLM Translate",
            "version": "1.0.1",
            "main": "index.js",
            "coreApi": "^1.1.0",
            "extensionApis": ["lyrics.translation": "^1.3.0"],
            "permissions": [
                "secrets": "own",
                "network": ["https://api.llm.invalid"]
            ],
            "contributes": [
                "providers": [[
                    "type": "lyrics.translation",
                    "id": "llm",
                    "name": "LLM Translator",
                    "languages": ["zh-CN", "en"],
                    "timeoutSeconds": 60,
                    "cacheControl": true
                ]],
                "configuration": [
                    "api-key": ["title": "Key", "type": "string", "default": "", "format": "secret"],
                    "endpoint": ["title": "Endpoint", "type": "string", "default": "http://127.0.0.1:11434/v1/chat/completions", "format": "endpoint"],
                    "model": ["title": "Model", "type": "string", "default": "llama3", "enum": ["llama3", "gpt-4o-mini"]],
                    "enabled-ctx": ["title": "Context", "type": "boolean", "default": true]
                ]
            ]
        ]
        let manifest = try PluginManifest.parse(makePlatformManifestData(manifestObject))

        secrets.writeSecrets(pluginID: "llm-translate", entries: ["api-key": "sk-test-123"])
        settings.writeSetting(pluginID: "llm-translate", key: "configuration:model", value: "\"gpt-4o-mini\"")

        var capturedRequests: [URLRequest] = []
        MockPluginURLProtocol.setHandler { request in
            capturedRequests.append(request)
            let body = try JSONSerialization.data(withJSONObject: [
                "translated": "你好世界"
            ])
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, body)
        }

        let code = #"""
        exports.activate = async function(context) {
          let configChanges = 0;
          context.subscriptions.push(context.configuration.onDidChange(() => { configChanges += 1; }));
          context.storage.set('booted', true);
          await context.cache.set('last-model', context.configuration.get('model'));

          context.extensions.register('lyrics.translation', 'llm', {
            async translate(request, callCtx) {
              const allCfg = context.configuration.all();
              const apiKey = context.secrets.get('api-key');
              const cachedModel = await context.cache.get('last-model');
              const raw = await context.network.fetchText(allCfg.endpoint, {
                method: 'POST',
                headers: {
                  'Authorization': 'Bearer ' + apiKey,
                  'Content-Type': 'application/json'
                },
                body: JSON.stringify({ model: cachedModel, lines: request.document.lines, requestId: callCtx.requestId })
              });
              const parsed = JSON.parse(raw);
              const count = (context.storage.get('calls') || 0) + 1;
              context.storage.set('calls', count);
              return {
                documentId: request.document.id,
                documentRevision: request.document.revision,
                targetLanguage: request.targetLanguage,
                lines: request.document.lines.map(line => ({
                  lineId: line.id,
                  text: parsed.translated + '|' + allCfg.model + '|' + count + '|' + configChanges + '|' + Boolean(callCtx.timeoutMs === 60000) + '|' + context.apiVersions.coreApi
                }))
              };
            },
            async clearTranslation(request) {
              context.storage.set('cleared', request.document.trackId + ':' + request.targetLanguage);
              await context.cache.delete('last-model');
            }
          });
        };
        """#
        let codeData = Data(code.utf8)
        let requestObject: [String: Any] = [
            "document": [
                "id": "doc-1",
                "revision": "rev-1",
                "trackId": "track-42",
                "lines": [["id": "l1", "text": "Hello world"]]
            ],
            "targetLanguage": "zh-CN",
            "cacheMode": "reload"
        ]

        // Call translate via loopback HTTP endpoint configured in `endpoint`
        let resultData = try await runtime.call(
            pluginID: manifest.id,
            main: manifest.main,
            code: codeData,
            codeDigest: digest(codeData),
            method: "translate",
            args: [requestObject],
            timeout: 5,
            manifest: manifest
        )
        let result = try JSONSerialization.jsonObject(with: resultData) as? [String: Any]
        XCTAssertEqual(result?["documentId"] as? String, "doc-1")
        XCTAssertEqual(result?["documentRevision"] as? String, "rev-1")
        XCTAssertEqual(result?["targetLanguage"] as? String, "zh-CN")
        let lines = result?["lines"] as? [[String: String]]
        XCTAssertEqual(lines?.first?["lineId"], "l1")
        XCTAssertEqual(lines?.first?["text"], "你好世界|gpt-4o-mini|1|0|true|1.1.0")
        XCTAssertEqual(capturedRequests.first?.url?.absoluteString, "http://127.0.0.1:11434/v1/chat/completions")
        XCTAssertEqual(capturedRequests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-123")
        XCTAssertEqual(settings.readSetting(pluginID: "llm-translate", key: "storage:calls"), "1")

        // Notify configuration change and verify listener fired on next translate
        await runtime.notifyConfigurationChanged(pluginID: manifest.id)
        let secondData = try await runtime.call(
            pluginID: manifest.id,
            main: manifest.main,
            code: codeData,
            codeDigest: digest(codeData),
            method: "translate",
            args: [requestObject],
            timeout: 5,
            manifest: manifest
        )
        let secondResult = try JSONSerialization.jsonObject(with: secondData) as? [String: Any]
        let secondLines = secondResult?["lines"] as? [[String: String]]
        XCTAssertEqual(secondLines?.first?["text"], "你好世界|gpt-4o-mini|2|1|true|1.1.0")

        // Call clearTranslation
        let clearData = try await runtime.call(
            pluginID: manifest.id,
            main: manifest.main,
            code: codeData,
            codeDigest: digest(codeData),
            method: "clearTranslation",
            args: [requestObject],
            timeout: 5,
            manifest: manifest
        )
        XCTAssertEqual(String(data: clearData, encoding: .utf8), "null")
        XCTAssertEqual(settings.readSetting(pluginID: "llm-translate", key: "storage:cleared"), "\"track-42:zh-CN\"")
    }

    func testPlatformMusicSourcePluginSearchAndInvoke() async throws {
        let manifestObject: [String: Any] = [
            "manifestVersion": 1,
            "id": "plat-music",
            "name": "Platform Music",
            "version": "1.0.0",
            "main": "index.js",
            "coreApi": "^1.1.0",
            "extensionApis": ["music.source": "^1.0.0"],
            "contributes": [
                "providers": [[
                    "type": "music.source",
                    "id": "plat-music",
                    "name": "Platform Music"
                ]]
            ]
        ]
        let manifest = try PluginManifest.parse(makePlatformManifestData(manifestObject))
        XCTAssertNil(manifest.blocked)
        XCTAssertEqual(manifest.providerTypes, ["music.source"])
        XCTAssertTrue(manifest.capabilities.contains("search"))

        let code = #"""
        exports.activate = async function(context) {
          context.extensions.register('music.source', 'plat-music', {
            provider: {
              id: 'plat-music',
              requiresCookie() { return false; },
              getCoverUrl(song) { return 'https://cover.invalid/' + song.songmid + '.jpg'; },
              async searchMusic(query, limit) {
                return [{ songmid: 'pm1', songname: query + '-platform', singer: [{ name: 'Singer' }], interval: 180 }].slice(0, limit);
              },
              async getRecommendedSongs() { return []; },
              async getMusicUrl(id, quality) { return { url: 'https://audio.invalid/' + id + '.mp3', bitrate: '320 kbps', quality }; },
              async getLyrics() { return null; },
              async getPlaylists() { return []; },
              async getPlaylistSongs() { return []; }
            },
            async validateCookie() { return { valid: true }; },
            async invoke(action, args) {
              return { action, args, coreApi: context.apiVersions.coreApi };
            },
            streamHeaders() { return { 'User-Agent': 'PlatformMusic/1.0' }; }
          });
        };
        """#
        let codeData = Data(code.utf8)

        let searchData = try await runtime.call(
            pluginID: manifest.id,
            main: manifest.main,
            code: codeData,
            codeDigest: digest(codeData),
            method: "search",
            args: ["夜曲", 5],
            timeout: 5,
            manifest: manifest
        )
        let songs = try JSONDecoder().decode([PluginSong].self, from: searchData)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].songmid, "pm1")
        XCTAssertEqual(songs[0].songname, "夜曲-platform")
        XCTAssertEqual(songs[0].coverURL?.absoluteString, "https://cover.invalid/pm1.jpg")

        let invokeData = try await runtime.call(
            pluginID: manifest.id,
            main: manifest.main,
            code: codeData,
            codeDigest: digest(codeData),
            method: "invoke",
            args: ["ping", ["ok"]],
            timeout: 5,
            manifest: manifest
        )
        let invoked = try JSONSerialization.jsonObject(with: invokeData) as? [String: Any]
        XCTAssertEqual(invoked?["action"] as? String, "ping")
        XCTAssertEqual(invoked?["coreApi"] as? String, "1.1.0")
        XCTAssertEqual(invoked?["args"] as? [String], ["ok"])
    }

    func testPlatformValidationAndOriginEnforcement() async throws {
        let manifestObject: [String: Any] = [
            "manifestVersion": 1,
            "id": "strict-tr",
            "name": "Strict Translator",
            "version": "1.0.0",
            "main": "main.js",
            "coreApi": "^1.1.0",
            "extensionApis": ["lyrics.translation": "^1.3.0"],
            "permissions": ["network": ["https://allowed.invalid"]],
            "contributes": [
                "providers": [[
                    "type": "lyrics.translation",
                    "id": "strict",
                    "name": "Strict"
                ]]
            ]
        ]
        let manifest = try PluginManifest.parse(makePlatformManifestData(manifestObject))

        let badOriginCode = #"""
        exports.activate = (context) => {
          context.extensions.register('lyrics.translation', 'strict', {
            async translate(req) {
              await context.network.fetchText('https://blocked.invalid/api');
              return { documentId: req.document.id, documentRevision: req.document.revision, targetLanguage: req.targetLanguage, lines: [] };
            }
          });
        };
        """#
        let req: [String: Any] = [
            "document": ["id": "d1", "revision": "r1", "trackId": "t1", "lines": [["id": "l1", "text": "Hi"]]],
            "targetLanguage": "zh"
        ]
        do {
            _ = try await runtime.call(
                pluginID: manifest.id,
                main: manifest.main,
                code: Data(badOriginCode.utf8),
                codeDigest: digest(Data(badOriginCode.utf8)),
                method: "translate",
                args: [req],
                timeout: 5,
                manifest: manifest
            )
            XCTFail("Expected non-declared origin fetchText to fail")
        } catch {
            XCTAssertEqual(error as? PluginError, .failed)
        }

        // clearTranslation without cacheControl -> .unsupported
        do {
            _ = try await runtime.call(
                pluginID: manifest.id,
                main: manifest.main,
                code: Data(badOriginCode.utf8),
                codeDigest: digest(Data(badOriginCode.utf8)),
                method: "clearTranslation",
                args: [req],
                timeout: 5,
                manifest: manifest
            )
            XCTFail("Expected clearTranslation without cacheControl to fail with .unsupported")
        } catch {
            XCTAssertEqual(error as? PluginError, .unsupported)
        }

        // Mismatched documentRevision in translate result -> .invalidResult
        let badResultCode = #"""
        exports.activate = (context) => {
          context.extensions.register('lyrics.translation', 'strict', {
            async translate(req) {
              return { documentId: req.document.id, documentRevision: 'wrong', targetLanguage: req.targetLanguage, lines: [] };
            }
          });
        };
        """#
        do {
            _ = try await runtime.call(
                pluginID: manifest.id,
                main: manifest.main,
                code: Data(badResultCode.utf8),
                codeDigest: digest(Data(badResultCode.utf8)),
                method: "translate",
                args: [req],
                timeout: 5,
                manifest: manifest
            )
            XCTFail("Expected mismatched revision to fail with .invalidResult")
        } catch {
            XCTAssertEqual(error as? PluginError, .invalidResult)
        }

        // Unregistered declared provider -> .incompatible
        let noRegCode = "exports.activate = () => {};"
        do {
            _ = try await runtime.call(
                pluginID: manifest.id,
                main: manifest.main,
                code: Data(noRegCode.utf8),
                codeDigest: digest(Data(noRegCode.utf8)),
                method: "translate",
                args: [req],
                timeout: 5,
                manifest: manifest
            )
            XCTFail("Expected missing provider registration to fail with .incompatible")
        } catch {
            XCTAssertEqual(error as? PluginError, .incompatible)
        }
    }
}
