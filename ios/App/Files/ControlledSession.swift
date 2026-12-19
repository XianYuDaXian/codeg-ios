import Foundation

/// URLSession that never follows redirects and only accepts the exact request URL.
final class ControlledSession: NSObject, URLSessionDataDelegate {
    struct Outcome {
        var response: HTTPURLResponse
        var data: Data
    }

    private struct Job {
        var expected: URL
        var maxBytes: Int64
        var received: Int64 = 0
        var stream: FileHandle?
        var data = Data()
        var response: HTTPURLResponse?
        var failure: Error?
        var continuation: CheckedContinuation<Outcome, Error>?
    }

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func invalidate() {
        session.invalidateAndCancel()
        failAll(FileFlowError(message: "传输已取消"))
    }

    func upload(request: URLRequest, file: URL, maxBytes: Int64) async throws -> Outcome {
        try await perform(request, maxBytes: maxBytes, streamTo: nil) { session in
            session.uploadTask(with: request, fromFile: file)
        }
    }

    func data(request: URLRequest, maxBytes: Int64, streamTo: URL?) async throws -> Outcome {
        try await perform(request, maxBytes: maxBytes, streamTo: streamTo) { session in
            session.dataTask(with: request)
        }
    }

    private func perform(
        _ request: URLRequest,
        maxBytes: Int64,
        streamTo: URL?,
        make: (URLSession) -> URLSessionTask
    ) async throws -> Outcome {
        guard let url = request.url, Self.isControlledRequest(url) else {
            throw FileFlowError(message: "请求地址不在受控端点内")
        }
        var handle: FileHandle?
        if let streamTo {
            if FileManager.default.fileExists(atPath: streamTo.path) {
                try FileManager.default.removeItem(at: streamTo)
            }
            guard FileManager.default.createFile(atPath: streamTo.path, contents: nil) else {
                throw FileFlowError(message: "无法写入临时文件")
            }
            handle = try FileHandle(forWritingTo: streamTo)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let task = make(session)
            lock.lock()
            jobs[task.taskIdentifier] = Job(
                expected: url,
                maxBytes: maxBytes,
                stream: handle,
                continuation: continuation
            )
            lock.unlock()
            task.resume()
        }
    }

    static func isControlledRequest(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil, components.user == nil,
              let origin = try? CodegOrigin.parse(url.absoluteString),
              origin.matches(url)
        else { return false }
        let path = components.path
        if path.hasSuffix("/api/upload_attachment") { return true }
        if path.hasSuffix("/api/download_workspace_file") { return true }
        let prefix = "/api/workspace_download/"
        guard path.contains(prefix) else { return false }
        let ticket = path.components(separatedBy: prefix).last ?? ""
        return ticket.count == 32 && ticket.allSatisfy(\.isHexDigit) && !ticket.contains("/")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        setFailure(task.taskIdentifier, FileFlowError(message: "服务器返回了重定向，已拒绝"))
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let identifier = dataTask.taskIdentifier
        lock.lock()
        guard var job = jobs[identifier] else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse,
              let responseURL = http.url,
              CodegOrigin.sameResource(responseURL, job.expected)
        else {
            job.failure = FileFlowError(message: "已拒绝非预期的响应地址")
            jobs[identifier] = job
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if (300 ..< 400).contains(http.statusCode) {
            job.failure = FileFlowError(message: "服务器返回了重定向，已拒绝")
            jobs[identifier] = job
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > job.maxBytes {
            job.failure = FileFlowError(message: "响应超过大小限制")
            jobs[identifier] = job
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        job.response = http
        jobs[identifier] = job
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let identifier = dataTask.taskIdentifier
        lock.lock()
        guard var job = jobs[identifier] else {
            lock.unlock()
            return
        }
        if job.received + Int64(data.count) > job.maxBytes {
            job.failure = FileFlowError(message: "响应超过大小限制")
            jobs[identifier] = job
            lock.unlock()
            dataTask.cancel()
            return
        }
        job.received += Int64(data.count)
        if let stream = job.stream {
            do {
                try stream.write(contentsOf: data)
            } catch {
                job.failure = FileFlowError(message: "无法写入临时文件")
                jobs[identifier] = job
                lock.unlock()
                dataTask.cancel()
                return
            }
        } else {
            job.data.append(data)
        }
        jobs[identifier] = job
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let identifier = task.taskIdentifier
        lock.lock()
        let job = jobs.removeValue(forKey: identifier)
        lock.unlock()
        if let stream = job?.stream {
            try? stream.synchronize()
            try? stream.close()
        }
        guard let continuation = job?.continuation else { return }
        if let failure = job?.failure {
            continuation.resume(throwing: failure)
            return
        }
        if let error {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                continuation.resume(throwing: FileFlowError(message: "传输已取消"))
            } else {
                continuation.resume(throwing: FileFlowError(message: "无法连接服务器"))
            }
            return
        }
        guard let response = job?.response else {
            continuation.resume(throwing: FileFlowError(message: "服务器没有返回响应"))
            return
        }
        continuation.resume(returning: Outcome(response: response, data: job?.data ?? Data()))
    }

    private func setFailure(_ identifier: Int, _ error: Error) {
        lock.lock()
        jobs[identifier]?.failure = error
        lock.unlock()
    }

    private func failAll(_ error: Error) {
        lock.lock()
        let pending = jobs
        jobs.removeAll()
        lock.unlock()
        for job in pending.values {
            try? job.stream?.close()
            job.continuation?.resume(throwing: error)
        }
    }
}

enum MultipartBody {
    static func write(file: URL, fileName: String, mime: String, sessionID: String?) throws -> (url: URL, boundary: String) {
        let boundary = "codeg" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("codeg-body-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: dest.path, contents: nil) else {
            throw FileFlowError(message: "无法创建上传内容")
        }
        let output = try FileHandle(forWritingTo: dest)
        do {
            if let sessionID {
                try write(output, "--\(boundary)\r\nContent-Disposition: form-data; name=\"session_id\"\r\n\r\n\(sessionID)\r\n")
            }
            let ascii = asciiFilename(fileName)
            let encoded = fileName.addingPercentEncoding(withAllowedCharacters: filenameStars) ?? ascii
            let type = safeMime(mime)
            try write(
                output,
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)\r\nContent-Type: \(type)\r\n\r\n"
            )
            let input = try FileHandle(forReadingFrom: file)
            while true {
                let chunk = try input.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { break }
                try output.write(contentsOf: chunk)
            }
            try input.close()
            try write(output, "\r\n--\(boundary)--\r\n")
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        return (dest, boundary)
    }

    static func safeMime(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 && $0.value != 0x3B && $0.value != 0x22 })
        else { return "application/octet-stream" }
        return raw
    }

    private static let filenameStars: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "._-")
        return set
    }()

    private static func asciiFilename(_ name: String) -> String {
        let mapped = String(name.unicodeScalars.map { scalar in
            if scalar.value > 32 && scalar.value < 127 && scalar != "\"" && scalar != "\\" {
                return Character(scalar)
            }
            return "_"
        })
        return mapped.isEmpty ? "file" : mapped
    }

    private static func write(_ handle: FileHandle, _ string: String) throws {
        guard let data = string.data(using: .utf8) else {
            throw FileFlowError(message: "无法编码上传内容")
        }
        try handle.write(contentsOf: data)
    }
}

enum DispositionName {
    static func parse(_ header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        if let star = header.range(of: "filename\\*=(?:UTF-8|utf-8)''", options: .regularExpression) {
            let tail = header[star.upperBound...]
            let raw = tail.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let decoded = raw.trimmingCharacters(in: .whitespacesAndNewlines).removingPercentEncoding
            if let decoded, !decoded.isEmpty {
                return CodegNames.fileName(decoded)
            }
        }
        if let marker = header.range(of: "filename=\"", options: .caseInsensitive) {
            let rest = header[marker.upperBound...]
            if let end = rest.firstIndex(of: "\"") {
                let name = String(rest[..<end])
                if !name.isEmpty { return CodegNames.fileName(name) }
            }
        }
        return nil
    }
}
