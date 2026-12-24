import Foundation

/// A download into memory that is stopped as soon as it passes its limit, whatever the server announced.
final class LimitedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// For the lyric services: keeps no addresses (they carry title and artist), answers or cookies on disk. (`var` for tests.)
    static var privately: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForResource = 30   // in all: a request's own limit starts again with every byte
        return URLSession(configuration: c)
    }()

    /// Earlier versions asked through `URLSession.shared`, which may have left those addresses in the app's cache on disk.
    static func forgetOldRequests(cache: URLCache = .shared, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "oldRequestsForgotten") else { return }
        cache.removeAllCachedResponses()
        defaults.set(true, forKey: "oldRequestsForgotten")
    }

    private let limit: Int
    private let completion: (Data?, HTTPURLResponse?) -> Void
    private var data = Data()   // these two: only on the session's delegate queue
    private var tooBig = false

    private init(limit: Int, completion: @escaping (Data?, HTTPURLResponse?) -> Void) {
        self.limit = limit
        self.completion = completion
    }

    /// Calls back once, off the main thread: nil data for an error or a too big answer.
    static func start(_ request: URLRequest, limit: Int, session: URLSession = privately,
                      completion: @escaping (Data?, HTTPURLResponse?) -> Void) {
        let task = session.dataTask(with: request)
        task.delegate = LimitedDownload(limit: limit, completion: completion)
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        tooBig = response.expectedContentLength > Int64(limit)
        completionHandler(tooBig ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard !tooBig else { return }
        if data.count + chunk.count > limit {
            tooBig = true
            data = Data()
            dataTask.cancel()
        } else {
            data.append(chunk)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completion(error == nil && !tooBig ? data : nil, task.response as? HTTPURLResponse)
    }
}
