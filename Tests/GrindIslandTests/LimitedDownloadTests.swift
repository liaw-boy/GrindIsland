import XCTest
@testable import GrindIsland

final class LimitedDownloadTests: XCTestCase {
    /// A made-up server (nothing leaves the Mac): sends 1000 bytes at a time until it is stopped or done.
    private final class Server: URLProtocol, @unchecked Sendable {
        static var chunks = 0, sent = 0, announced: Int?
        static var stopped: XCTestExpectation?
        private var over = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let head = Self.announced.map { ["Content-Length": String($0)] } ?? [:]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: head)!, cacheStoragePolicy: .notAllowed)
            send()
        }
        private func send() {
            guard !over else { return }
            guard Self.sent < Self.chunks else { client?.urlProtocolDidFinishLoading(self); return }
            Self.sent += 1
            client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 1000))
            let loop = CFRunLoopGetCurrent()
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { DispatchQueue.global().asyncAfter(deadline: .now() + 0.002) {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { self.send() }
                CFRunLoopWakeUp(loop)
            } }
            CFRunLoopWakeUp(loop)
        }
        override func stopLoading() { over = true; Self.stopped?.fulfill() }
    }

    private func download(chunks: Int, announced: Int? = nil, limit: Int) -> Data? {
        Server.chunks = chunks; Server.sent = 0; Server.announced = announced
        Server.stopped = expectation(description: "the transfer ended")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Server.self]
        let done = expectation(description: "called back once")
        var result: Data?
        LimitedDownload.start(URLRequest(url: URL(string: "https://example.com/demo")!), limit: limit, session: URLSession(configuration: config)) { data, _ in
            result = data
            done.fulfill()
        }
        wait(for: [done, Server.stopped!], timeout: 20)
        return result
    }

    func testAnAnswerWithinTheLimitArrivesWhole() {
        XCTAssertEqual(download(chunks: 5, limit: 5000)?.count, 5000)
    }

    func testAnEndlessAnswerIsStoppedAtTheLimit() {
        XCTAssertNil(download(chunks: 5000, limit: 5000))
        XCTAssertLessThan(Server.sent, 2500, "stopped, not read to the end")
    }

    func testAnAnnouncedTooBigAnswerIsNotRead() {
        XCTAssertNil(download(chunks: 5000, announced: 5_000_000, limit: 5000))
        XCTAssertLessThan(Server.sent, 2500)
    }

    func testLyricAddressesAreNotKeptOnDisk() {
        XCTAssertNotIdentical(LimitedDownload.privately.configuration.urlCache, URLCache.shared)
        XCTAssertEqual(LimitedDownload.privately.configuration.urlCache?.diskCapacity ?? 0, 0)
    }

    func testALyricRequestHasALimitInAll() {
        XCTAssertEqual(LimitedDownload.privately.configuration.timeoutIntervalForResource, 30)
    }

    func testOldAddressesAreForgottenOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString)"), suite = "cache-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), cache = URLCache(memoryCapacity: 100_000, diskCapacity: 1_000_000, directory: dir)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let request = URLRequest(url: URL(string: "https://example.com/search?q=demo")!)
        func remember() {
            cache.storeCachedResponse(CachedURLResponse(response: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data: Data([1])), for: request)
        }
        remember()
        XCTAssertNotNil(cache.cachedResponse(for: request), "precondition")
        LimitedDownload.forgetOldRequests(cache: cache, defaults: defaults)
        XCTAssertNil(cache.cachedResponse(for: request))
        remember()
        LimitedDownload.forgetOldRequests(cache: cache, defaults: defaults)
        XCTAssertNotNil(cache.cachedResponse(for: request), "only once")
    }

    func testAHugeTranslationIsNotKept() {
        let huge = String(repeating: "[00:01.00]x\n", count: 20_000)
        XCTAssertEqual(LyricService.usable(.init(lrc: "[00:01.00]a", translation: huge)), .init(lrc: "[00:01.00]a", translation: nil))
        XCTAssertEqual(LyricService.usable(.init(lrc: "[00:01.00]a", translation: "[00:01.00]b"))?.translation, "[00:01.00]b")
        XCTAssertNil(LyricService.usable(.init(lrc: huge, translation: nil)))
        XCTAssertNil(LyricService.usable(.init(lrc: "no times", translation: nil)))
    }
}
