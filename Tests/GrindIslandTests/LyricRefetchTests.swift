import XCTest
@testable import GrindIsland

/// "重新抓取" while the network is down: every request fails here, nothing reaches the internet.
final class LyricRefetchTests: XCTestCase {
    private final class Offline: URLProtocol {
        static var requests = 0
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests += 1
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    func testFailedRefetchKeepsTheLyrics() {
        let config = URLSessionConfiguration.ephemeral, online = LimitedDownload.privately
        config.protocolClasses = [Offline.self]
        LimitedDownload.privately = URLSession(configuration: config)
        defer { LimitedDownload.privately = online }
        let s = LyricService.shared
        defer { s.clear(); s.payloadMemo = [:] }
        s.payloadMemo["v1|Demo Song|Demo Artist|200"] = LyricPayload(lrc: "[00:01.00]la la", translation: nil)
        func waitUntilLoaded() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let end = Date().addingTimeInterval(5)
            while s.isLoading, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        s.fetchLyrics(title: "Demo Song", artist: "Demo Artist", duration: 200)
        waitUntilLoaded()
        XCTAssertEqual(s.currentLyrics?.lines.map(\.text), ["la la"])

        s.refetch(title: "Demo Song", artist: "Demo Artist", duration: 200)
        waitUntilLoaded()
        XCTAssertGreaterThan(Offline.requests, 0, "the network was asked")
        XCTAssertFalse(s.isLoading)
        XCTAssertEqual(s.currentLyrics?.lines.map(\.text), ["la la"])
    }
}
