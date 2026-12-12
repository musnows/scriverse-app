import Foundation

// 所有任务及其回调都在同一个串行队列上，避免取消、切换工作区和流结束时重复回调。
final class WorkspaceHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Completion = (Result<(HTTPURLResponse, Data), Error>) -> Void

    private final class Transfer {
        let id: String
        let limit: Int
        let headers: ((HTTPURLResponse) -> Void)?
        let chunk: ((Data) -> Void)?
        let progress: ((Int64, Int64) -> Void)?
        let complete: Completion
        var body = Data()
        var received = 0
        var failure: Error?

        init(id: String, limit: Int, headers: ((HTTPURLResponse) -> Void)?, chunk: ((Data) -> Void)?,
             progress: ((Int64, Int64) -> Void)?, complete: @escaping Completion) {
            self.id = id
            self.limit = limit
            self.headers = headers
            self.chunk = chunk
            self.progress = progress
            self.complete = complete
        }
    }

    static let responseLimit = 64 * 1024 * 1024
    let queue = DispatchQueue(label: "top.scriverse.workspace.network")
    private var transfers: [Int: Transfer] = [:]
    private var tasks: [String: URLSessionDataTask] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        return URLSession(configuration: config, delegate: self, delegateQueue: callbacks)
    }()

    func send(_ request: URLRequest, id: String, limit: Int = responseLimit,
              headers: ((HTTPURLResponse) -> Void)? = nil, chunk: ((Data) -> Void)? = nil,
              progress: ((Int64, Int64) -> Void)? = nil, complete: @escaping Completion) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard tasks[id] == nil else { complete(.failure(URLError(.badURL))); return }
        let task = session.dataTask(with: request)
        transfers[task.taskIdentifier] = Transfer(id: id, limit: limit, headers: headers, chunk: chunk,
                                                  progress: progress, complete: complete)
        tasks[id] = task
        task.resume()
    }

    func cancel(_ id: String) {
        dispatchPrecondition(condition: .onQueue(queue))
        tasks[id]?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfers[dataTask.taskIdentifier], let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        if response.expectedContentLength > transfer.limit {
            transfer.failure = URLError(.dataLengthExceedsMaximum)
            completionHandler(.cancel)
            return
        }
        transfer.headers?(http)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfers[dataTask.taskIdentifier], transfer.failure == nil else { return }
        transfer.received += data.count
        guard transfer.received <= transfer.limit else {
            transfer.failure = URLError(.dataLengthExceedsMaximum)
            dataTask.cancel()
            return
        }
        if let chunk = transfer.chunk { chunk(data) } else { transfer.body.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        transfers[task.taskIdentifier]?.progress?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = transfers.removeValue(forKey: task.taskIdentifier) else { return }
        tasks.removeValue(forKey: transfer.id)
        if let error = transfer.failure ?? error {
            transfer.complete(.failure(error))
        } else if let response = task.response as? HTTPURLResponse {
            transfer.complete(.success((response, transfer.body)))
        } else {
            transfer.complete(.failure(URLError(.badServerResponse)))
        }
    }
}
