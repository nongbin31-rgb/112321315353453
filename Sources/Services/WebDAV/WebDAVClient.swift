import Foundation

// MARK: - WebDAV 网络客户端（原生 URLSession + XMLParser + 302 重定向缓存 + 自签 TLS + 内网/公网自动切换）

public actor WebDAVClient {
    public static let shared = WebDAVClient()

    private struct RedirectCacheEntry: Sendable {
        let targetURL: URL
        let expiresAt: Date
    }

    private let bridge: WebDAVSessionBridge
    private let session: URLSession
    private var redirectCache: [String: RedirectCacheEntry] = [:]
    private let redirectCacheTTL: TimeInterval = 10 * 60 // 10 分钟 TTL

    private init() {
        let bridge = WebDAVSessionBridge()
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.bridge = bridge
        self.session = URLSession(configuration: config, delegate: bridge, delegateQueue: nil)
    }

    // MARK: - 公开 API

    /// 连接测试并探测服务器能力（校验 207 Multi-Status，并检测 HTTP Range 206 分段能力）
    public func testConnection(config: WebDAVServerConfig) async throws -> WebDAVConnectionDiagnostic {
        let usePublic = false
        let ep = config.endpointDescriptor(usePublic: usePublic)
        let (items, statusCode) = try await propfindDirectory(
            config: config,
            endpoint: ep,
            relativePath: "/",
            depth: 1
        )

        var supportsRange: Bool? = nil
        var rangeNote = "未检测到可测文件（目录中暂无文件，已按配置开启流式支持）"

        // 找一个现有文件（优先压缩包或任意非目录文件）探针 bytes=0-0
        if let probeFile = items.first(where: { !$0.isDirectory && $0.size > 0 && $0.isStreamableZipArchive })
            ?? items.first(where: { !$0.isDirectory && $0.size > 0 }) {
            let probeResult = await probeRangeSupport(
                config: config,
                endpoint: ep,
                relativePath: probeFile.relativePath
            )
            supportsRange = probeResult.supported
            rangeNote = probeResult.note
        } else {
            // 对根路径做一次轻量 HEAD/Range 检查响应头 Accept-Ranges
            let probeResult = await probeAcceptRangesHeader(config: config, endpoint: ep)
            supportsRange = probeResult.supported
            rangeNote = probeResult.note
        }

        return WebDAVConnectionDiagnostic(
            statusCode: statusCode,
            itemCount: items.count,
            sampleNames: Array(items.prefix(5).map(\.name)),
            usedPublicAddress: usePublic,
            supportsRange: supportsRange,
            rangeNote: rangeNote
        )
    }

    /// 枚举远端目录内容（支持内网失败自动切换公网，自动过滤目录自身项与隐藏系统项）
    public func listDirectory(serverID: String, relativePath: String) async throws -> [WebDAVFileItem] {
        guard let config = WebDAVServerStore.snapshotConfig(for: serverID) else {
            throw WebDAVClientError.serverNotFound(serverID)
        }
        return try await executeWithEndpointFallback(config: config) { endpoint in
            let (items, _) = try await self.propfindDirectory(
                config: config,
                endpoint: endpoint,
                relativePath: relativePath,
                depth: 1
            )
            return items
        }
    }

    /// 获取单个远端文件的精确元信息（size / eTag），依次尝试 PROPFIND Depth:0 与 HEAD
    public func statFile(serverID: String, relativePath: String) async throws -> (size: Int64, eTag: String) {
        guard let config = WebDAVServerStore.snapshotConfig(for: serverID) else {
            throw WebDAVClientError.serverNotFound(serverID)
        }
        return try await executeWithEndpointFallback(config: config) { endpoint in
            if let prop = try? await self.propfindSingleResource(
                config: config,
                endpoint: endpoint,
                relativePath: relativePath
            ), prop.size > 0 {
                return (prop.size, prop.eTag)
            }

            guard let url = endpoint.url(
                forRelativePath: relativePath,
                isDirectory: false,
                appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
            ) else {
                throw WebDAVClientError.invalidAddress(endpoint.displayURL)
            }

            var req = URLRequest(url: url, timeoutInterval: config.timeoutSeconds)
            req.httpMethod = "HEAD"
            self.applyAuthHeaderIfNeeded(to: &req, config: config)

            let (_, response) = try await self.performRequest(
                req,
                context: WebDAVTaskContext(
                    host: endpoint.host,
                    username: config.username,
                    password: config.password,
                    ignoreCertificateErrors: config.ignoreCertificateErrors,
                    maxResponseBytes: 1024 * 1024
                )
            )
            guard (200...299).contains(response.statusCode) else {
                if response.statusCode == 401 || response.statusCode == 403 {
                    throw WebDAVClientError.authenticationFailed
                }
                throw WebDAVClientError.unexpectedStatusCode(expected: 200, actual: response.statusCode)
            }
            let len = response.expectedContentLength > 0
                ? response.expectedContentLength
                : (Int64(Self.headerValue("Content-Length", in: response) ?? "") ?? 0)
            let eTag = Self.headerValue("ETag", in: response) ?? ""
            return (len, eTag)
        }
    }

    /// 整文件 GET 下载（主要用于散图单页直接读取）
    public func fetchData(serverID: String, relativePath: String) async throws -> Data {
        guard let config = WebDAVServerStore.snapshotConfig(for: serverID) else {
            throw WebDAVClientError.serverNotFound(serverID)
        }
        return try await executeWithEndpointFallback(config: config) { endpoint in
            guard let origURL = endpoint.url(
                forRelativePath: relativePath,
                isDirectory: false,
                appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
            ) else {
                throw WebDAVClientError.invalidAddress(endpoint.displayURL)
            }

            let resolvedURL = self.cachedRedirectURL(for: origURL) ?? origURL
            var req = URLRequest(url: resolvedURL, timeoutInterval: max(config.timeoutSeconds, 30))
            req.httpMethod = "GET"
            if resolvedURL == origURL {
                self.applyAuthHeaderIfNeeded(to: &req, config: config)
            }

            let (data, response, finalURL) = try await self.performRequestWithFinalURL(
                req,
                context: WebDAVTaskContext(
                    host: endpoint.host,
                    username: config.username,
                    password: config.password,
                    ignoreCertificateErrors: config.ignoreCertificateErrors,
                    maxResponseBytes: 96 * 1024 * 1024
                )
            )
            if response.statusCode == 401 || response.statusCode == 403 {
                throw WebDAVClientError.authenticationFailed
            }
            guard (200...299).contains(response.statusCode) else {
                throw WebDAVClientError.unexpectedStatusCode(expected: 200, actual: response.statusCode)
            }
            if let finalURL, finalURL != resolvedURL, finalURL.host != resolvedURL.host {
                self.storeRedirectURL(finalURL, for: origURL)
            }
            return data
        }
    }

    /// HTTP Range 分段拉取（严格校验 206 Partial Content 与精确字节长度）
    public func fetchRange(
        serverID: String,
        relativePath: String,
        offset: UInt64,
        length: Int
    ) async throws -> Data {
        guard length > 0 else { return Data() }
        guard let config = WebDAVServerStore.snapshotConfig(for: serverID) else {
            throw WebDAVClientError.serverNotFound(serverID)
        }

        return try await executeWithEndpointFallback(config: config) { endpoint in
            guard let origURL = endpoint.url(
                forRelativePath: relativePath,
                isDirectory: false,
                appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
            ) else {
                throw WebDAVClientError.invalidAddress(endpoint.displayURL)
            }

            let resolvedURL = self.cachedRedirectURL(for: origURL) ?? origURL
            let endByte = offset + UInt64(length) - 1
            var req = URLRequest(url: resolvedURL, timeoutInterval: max(config.timeoutSeconds, 30))
            req.httpMethod = "GET"
            req.setValue("bytes=\(offset)-\(endByte)", forHTTPHeaderField: "Range")
            if resolvedURL == origURL {
                self.applyAuthHeaderIfNeeded(to: &req, config: config)
            }

            // 如果服务端不守规矩无视 Range 返回 200 且文件远超所需长度，delegate 会第一时间中断连接，防止爆流量
            let capLimit = Int64(length) + 512 * 1024
            let (data, response, finalURL) = try await self.performRequestWithFinalURL(
                req,
                context: WebDAVTaskContext(
                    host: endpoint.host,
                    username: config.username,
                    password: config.password,
                    ignoreCertificateErrors: config.ignoreCertificateErrors,
                    maxResponseBytes: capLimit,
                    requirePartialContentIfLarge: true,
                    expectedPartialLength: Int64(length)
                )
            )

            if let finalURL, finalURL != resolvedURL, finalURL.host != resolvedURL.host {
                self.storeRedirectURL(finalURL, for: origURL)
            }

            if response.statusCode == 401 || response.statusCode == 403 {
                throw WebDAVClientError.authenticationFailed
            }
            if response.statusCode == 200 {
                // 如果请求区间恰为全文件且完整返回，也兼容
                if offset == 0 && data.count == length {
                    return data
                }
                throw WebDAVClientError.rangeNotSupported(detail: "服务器返回 HTTP 200 而非 206 Partial Content")
            }
            guard response.statusCode == 206 else {
                throw WebDAVClientError.unexpectedStatusCode(expected: 206, actual: response.statusCode)
            }
            guard data.count == length else {
                throw WebDAVClientError.rangeLengthMismatch(expected: length, actual: data.count)
            }
            return data
        }
    }

    // MARK: - 内网 / 公网双地址回退调度

    private func executeWithEndpointFallback<T>(
        config: WebDAVServerConfig,
        operation: (WebDAVEndpoint) async throws -> T
    ) async throws -> T {
        let preferPublic = config.hasPublicAddress
            && !config.publicHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && WebDAVServerStore.isUsingPublicAddress(for: config.id)

        let primary = config.endpointDescriptor(usePublic: preferPublic)

        do {
            return try await operation(primary)
        } catch let firstError {
            guard config.hasPublicAddress,
                  !config.publicHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Self.shouldAttemptFallback(for: firstError) else {
                throw firstError
            }

            let fallbackUsePublic = !preferPublic
            let secondary = config.endpointDescriptor(usePublic: fallbackUsePublic)
            guard secondary != primary else { throw firstError }

            let result = try await operation(secondary)
            await MainActor.run {
                WebDAVServerStore.shared.setUsingPublicAddress(fallbackUsePublic, for: config.id)
            }
            return result
        }
    }

    private static func shouldAttemptFallback(for error: Error) -> Bool {
        if error is CancellationError { return false }
        if case WebDAVClientError.authenticationFailed = error { return false }
        if case WebDAVClientError.certificateUntrusted = error { return false }
        return true
    }

    // MARK: - PROPFIND 与 Probe 实现

    private static let propfindBody: Data = """
    <?xml version="1.0" encoding="utf-8" ?>
    <D:propfind xmlns:D="DAV:">
      <D:prop>
        <D:displayname/>
        <D:getcontentlength/>
        <D:getlastmodified/>
        <D:creationdate/>
        <D:getetag/>
        <D:resourcetype/>
      </D:prop>
    </D:propfind>
    """.data(using: .utf8) ?? Data()

    private func propfindDirectory(
        config: WebDAVServerConfig,
        endpoint: WebDAVEndpoint,
        relativePath: String,
        depth: Int
    ) async throws -> (items: [WebDAVFileItem], statusCode: Int) {
        let primaryAppend = config.shouldAppendSlashAtFolderPathEnd
        do {
            return try await sendPropfind(
                config: config,
                endpoint: endpoint,
                relativePath: relativePath,
                depth: depth,
                appendSlash: primaryAppend
            )
        } catch WebDAVClientError.unexpectedStatusCode(_, let actual) where actual == 301 || actual == 302 || actual == 405 {
            // 兼容部分服务器对目录路径末尾斜杠敏感的情况
            return try await sendPropfind(
                config: config,
                endpoint: endpoint,
                relativePath: relativePath,
                depth: depth,
                appendSlash: !primaryAppend
            )
        }
    }

    private func sendPropfind(
        config: WebDAVServerConfig,
        endpoint: WebDAVEndpoint,
        relativePath: String,
        depth: Int,
        appendSlash: Bool
    ) async throws -> (items: [WebDAVFileItem], statusCode: Int) {
        guard let url = endpoint.url(
            forRelativePath: relativePath,
            isDirectory: true,
            appendSlashOnDir: appendSlash
        ) else {
            throw WebDAVClientError.invalidAddress(endpoint.displayURL)
        }

        var req = URLRequest(url: url, timeoutInterval: config.timeoutSeconds)
        req.httpMethod = "PROPFIND"
        req.httpBody = Self.propfindBody
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("\(depth)", forHTTPHeaderField: "Depth")
        applyAuthHeaderIfNeeded(to: &req, config: config)

        let (data, response) = try await performRequest(
            req,
            context: WebDAVTaskContext(
                host: endpoint.host,
                username: config.username,
                password: config.password,
                ignoreCertificateErrors: config.ignoreCertificateErrors,
                maxResponseBytes: 16 * 1024 * 1024
            )
        )

        if response.statusCode == 401 || response.statusCode == 403 {
            throw WebDAVClientError.authenticationFailed
        }
        guard response.statusCode == 207 else {
            throw WebDAVClientError.unexpectedStatusCode(expected: 207, actual: response.statusCode)
        }

        let items = try WebDAVXMLParser.parseDirectoryResponse(
            data: data,
            basePath: endpoint.basePath,
            requestedRelativePath: relativePath
        )
        return (items, response.statusCode)
    }

    private func propfindSingleResource(
        config: WebDAVServerConfig,
        endpoint: WebDAVEndpoint,
        relativePath: String
    ) async throws -> (size: Int64, eTag: String) {
        guard let url = endpoint.url(
            forRelativePath: relativePath,
            isDirectory: false,
            appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
        ) else {
            throw WebDAVClientError.invalidAddress(endpoint.displayURL)
        }

        var req = URLRequest(url: url, timeoutInterval: config.timeoutSeconds)
        req.httpMethod = "PROPFIND"
        req.httpBody = Self.propfindBody
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("0", forHTTPHeaderField: "Depth")
        applyAuthHeaderIfNeeded(to: &req, config: config)

        let (data, response) = try await performRequest(
            req,
            context: WebDAVTaskContext(
                host: endpoint.host,
                username: config.username,
                password: config.password,
                ignoreCertificateErrors: config.ignoreCertificateErrors,
                maxResponseBytes: 1024 * 1024
            )
        )

        guard response.statusCode == 207 else {
            throw WebDAVClientError.unexpectedStatusCode(expected: 207, actual: response.statusCode)
        }

        let rawItems = try WebDAVXMLParser.parseRawResponses(data: data, basePath: endpoint.basePath)
        if let first = rawItems.first(where: { !$0.isDirectory }) ?? rawItems.first {
            return (first.size, first.eTag)
        }
        return (0, "")
    }

    private func probeRangeSupport(
        config: WebDAVServerConfig,
        endpoint: WebDAVEndpoint,
        relativePath: String
    ) async -> (supported: Bool, note: String) {
        guard let url = endpoint.url(
            forRelativePath: relativePath,
            isDirectory: false,
            appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
        ) else {
            return (false, "探测路径无效")
        }

        var req = URLRequest(url: url, timeoutInterval: min(config.timeoutSeconds, 8))
        req.httpMethod = "GET"
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        applyAuthHeaderIfNeeded(to: &req, config: config)

        do {
            let (data, response) = try await performRequest(
                req,
                context: WebDAVTaskContext(
                    host: endpoint.host,
                    username: config.username,
                    password: config.password,
                    ignoreCertificateErrors: config.ignoreCertificateErrors,
                    maxResponseBytes: 4096,
                    requirePartialContentIfLarge: true,
                    expectedPartialLength: 1
                )
            )
            if response.statusCode == 206 && data.count == 1 {
                return (true, "实测 HTTP 206 Partial Content 成功，支持大 ZIP / CBZ 流式秒开")
            }
            if let acceptRanges = Self.headerValue("Accept-Ranges", in: response),
               acceptRanges.lowercased().contains("bytes") {
                return (true, "服务器声明支持 Accept-Ranges: bytes")
            }
            return (false, "服务器返回 HTTP \(response.statusCode)，不支持字节分段")
        } catch {
            return (false, "分段探测未通过（\(error.localizedDescription)）")
        }
    }

    private func probeAcceptRangesHeader(
        config: WebDAVServerConfig,
        endpoint: WebDAVEndpoint
    ) async -> (supported: Bool?, note: String) {
        guard let url = endpoint.url(
            forRelativePath: "/",
            isDirectory: true,
            appendSlashOnDir: config.shouldAppendSlashAtFolderPathEnd
        ) else {
            return (nil, "无法构造探测地址")
        }
        var req = URLRequest(url: url, timeoutInterval: min(config.timeoutSeconds, 6))
        req.httpMethod = "HEAD"
        applyAuthHeaderIfNeeded(to: &req, config: config)
        if let (_, response) = try? await performRequest(
            req,
            context: WebDAVTaskContext(
                host: endpoint.host,
                username: config.username,
                password: config.password,
                ignoreCertificateErrors: config.ignoreCertificateErrors,
                maxResponseBytes: 64 * 1024
            )
        ), let acceptRanges = Self.headerValue("Accept-Ranges", in: response),
           acceptRanges.lowercased().contains("bytes") {
            return (true, "响应头确认 Accept-Ranges: bytes")
        }
        return (nil, "根目录暂无文件可用于 bytes=0-0 实测；chfsgui / 多数服务端默认支持 Range 流式直读")
    }

    // MARK: - 认证、重定向缓存与底层 Session 执行

    private func applyAuthHeaderIfNeeded(to request: inout URLRequest, config: WebDAVServerConfig) {
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty || !config.password.isEmpty else { return }
        let pair = "\(user):\(config.password)"
        if let encoded = pair.data(using: .utf8)?.base64EncodedString() {
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
    }

    private func cachedRedirectURL(for originalURL: URL) -> URL? {
        guard let entry = redirectCache[originalURL.absoluteString] else { return nil }
        if entry.expiresAt > Date() {
            return entry.targetURL
        }
        redirectCache.removeValue(forKey: originalURL.absoluteString)
        return nil
    }

    private func storeRedirectURL(_ target: URL, for originalURL: URL) {
        if redirectCache.count > 256 {
            let now = Date()
            redirectCache = redirectCache.filter { $0.value.expiresAt > now }
        }
        redirectCache[originalURL.absoluteString] = RedirectCacheEntry(
            targetURL: target,
            expiresAt: Date().addingTimeInterval(redirectCacheTTL)
        )
    }

    private func performRequest(
        _ request: URLRequest,
        context: WebDAVTaskContext
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response, _) = try await performRequestWithFinalURL(request, context: context)
        return (data, response)
    }

    private func performRequestWithFinalURL(
        _ request: URLRequest,
        context: WebDAVTaskContext
    ) async throws -> (Data, HTTPURLResponse, URL?) {
        try Task.checkCancellation()
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request)
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                bridge.register(token: token, task: task, context: context, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            bridge.cancel(token: token)
        }
    }

    private static func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        for (k, v) in response.allHeaderFields {
            if String(describing: k).caseInsensitiveCompare(name) == .orderedSame {
                return String(describing: v)
            }
        }
        return nil
    }
}

// MARK: - URLSession Delegate 桥接（自签名 HTTPS、认证质询、超限响应流熔断）

private final class WebDAVTaskContext: @unchecked Sendable {
    let host: String
    let username: String
    let password: String
    let ignoreCertificateErrors: Bool
    let maxResponseBytes: Int64
    let requirePartialContentIfLarge: Bool
    let expectedPartialLength: Int64

    var buffer = Data()
    var httpResponse: HTTPURLResponse?
    var finalURL: URL?
    var failureError: Error?

    init(
        host: String,
        username: String,
        password: String,
        ignoreCertificateErrors: Bool,
        maxResponseBytes: Int64,
        requirePartialContentIfLarge: Bool = false,
        expectedPartialLength: Int64 = 0
    ) {
        self.host = host
        self.username = username
        self.password = password
        self.ignoreCertificateErrors = ignoreCertificateErrors
        self.maxResponseBytes = maxResponseBytes
        self.requirePartialContentIfLarge = requirePartialContentIfLarge
        self.expectedPartialLength = expectedPartialLength
    }
}

private final class WebDAVSessionBridge: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Entry {
        let token: UUID
        weak var task: URLSessionTask?
        let context: WebDAVTaskContext
        var continuation: CheckedContinuation<(Data, HTTPURLResponse, URL?), Error>?
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]
    private var tokenToTaskID: [UUID: Int] = [:]

    func register(
        token: UUID,
        task: URLSessionTask,
        context: WebDAVTaskContext,
        continuation: CheckedContinuation<(Data, HTTPURLResponse, URL?), Error>
    ) {
        lock.lock()
        entries[task.taskIdentifier] = Entry(
            token: token,
            task: task,
            context: context,
            continuation: continuation
        )
        tokenToTaskID[token] = task.taskIdentifier
        lock.unlock()
    }

    func cancel(token: UUID) {
        var taskToCancel: URLSessionTask?
        var contToResume: CheckedContinuation<(Data, HTTPURLResponse, URL?), Error>?
        lock.lock()
        if let taskID = tokenToTaskID.removeValue(forKey: token),
           let entry = entries.removeValue(forKey: taskID) {
            taskToCancel = entry.task
            contToResume = entry.continuation
        }
        lock.unlock()

        taskToCancel?.cancel()
        contToResume?.resume(throwing: CancellationError())
    }

    private func context(for task: URLSessionTask) -> WebDAVTaskContext? {
        lock.lock()
        let ctx = entries[task.taskIdentifier]?.context
        lock.unlock()
        return ctx
    }

    private func takeContinuation(for task: URLSessionTask) -> (WebDAVTaskContext, CheckedContinuation<(Data, HTTPURLResponse, URL?), Error>)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries.removeValue(forKey: task.taskIdentifier) else {
            return nil
        }
        tokenToTaskID.removeValue(forKey: entry.token)
        guard let cont = entry.continuation else {
            return nil
        }
        return (entry.context, cont)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let ctx = context(for: task) {
            ctx.finalURL = request.url
        }
        // PROPFIND 重定向保留原始 HTTP 方法和请求体
        if let origMethod = task.originalRequest?.httpMethod,
           origMethod.uppercased() != "GET",
           origMethod.uppercased() != "HEAD" {
            var adjusted = request
            adjusted.httpMethod = origMethod
            adjusted.httpBody = task.originalRequest?.httpBody
            for (k, v) in task.originalRequest?.allHTTPHeaderFields ?? [:] {
                if adjusted.value(forHTTPHeaderField: k) == nil {
                    adjusted.setValue(v, forHTTPHeaderField: k)
                }
            }
            completionHandler(adjusted)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let ctx = context(for: task) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            if ctx.ignoreCertificateErrors {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }

        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest {
            if challenge.previousFailureCount == 0,
               (!ctx.username.isEmpty || !ctx.password.isEmpty) {
                let cred = URLCredential(user: ctx.username, password: ctx.password, persistence: .forSession)
                completionHandler(.useCredential, cred)
                return
            }
            ctx.failureError = WebDAVClientError.authenticationFailed
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let ctx = context(for: dataTask),
              let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }
        ctx.httpResponse = http
        if let final = http.url {
            ctx.finalURL = final
        }

        // 若调用方要求 Range 206，而服务端无视 Range 直接返回 200 且文件尺寸不匹配，立刻掐断以免整包拖垮流量
        if ctx.requirePartialContentIfLarge && http.statusCode == 200 {
            if http.expectedContentLength > ctx.expectedPartialLength {
                ctx.failureError = WebDAVClientError.rangeNotSupported(
                    detail: "服务器忽略 Range 头返回全量文件（\(http.expectedContentLength) B），已自动熔断"
                )
                completionHandler(.cancel)
                return
            }
        }

        if http.expectedContentLength > ctx.maxResponseBytes {
            ctx.failureError = WebDAVClientError.networkError("响应体积超出单次流式上限（\(http.expectedContentLength) B）")
            completionHandler(.cancel)
            return
        }

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let ctx = context(for: dataTask) else { return }
        if Int64(ctx.buffer.count + data.count) > ctx.maxResponseBytes {
            ctx.failureError = WebDAVClientError.rangeNotSupported(detail: "接收字节数超出预期分片上限")
            dataTask.cancel()
            return
        }
        ctx.buffer.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let (ctx, cont) = takeContinuation(for: task) else { return }

        if let customErr = ctx.failureError {
            cont.resume(throwing: customErr)
            return
        }

        if let error = error as NSError? {
            if error.domain == NSURLErrorDomain,
               [NSURLErrorServerCertificateUntrusted,
                NSURLErrorServerCertificateHasBadDate,
                NSURLErrorServerCertificateHasUnknownRoot,
                NSURLErrorServerCertificateNotYetValid,
                NSURLErrorSecureConnectionFailed,
                NSURLErrorClientCertificateRejected].contains(error.code) {
                cont.resume(throwing: WebDAVClientError.certificateUntrusted(
                    host: ctx.host,
                    underlyingMessage: error.localizedDescription
                ))
                return
            }
            cont.resume(throwing: WebDAVClientError.networkError(error.localizedDescription))
            return
        }

        guard let http = ctx.httpResponse else {
            cont.resume(throwing: WebDAVClientError.networkError("服务器未返回有效的 HTTP 响应"))
            return
        }

        cont.resume(returning: (ctx.buffer, http, ctx.finalURL))
    }
}

// MARK: - WebDAV XML 解析器（兼容标准 DAV / D: / lp1: / chfs / AList 多种格式）

public enum WebDAVXMLParser {
    public static func parseDirectoryResponse(
        data: Data,
        basePath: String,
        requestedRelativePath: String
    ) throws -> [WebDAVFileItem] {
        let all = try parseRawResponses(data: data, basePath: basePath)
        let normReq = WebDAVEndpoint.normalizeRelativePath(requestedRelativePath)

        var seenPaths = Set<String>()
        var result: [WebDAVFileItem] = []

        for item in all {
            // 剔除当前目录自身那一条 PROPFIND response
            if item.relativePath == normReq {
                continue
            }
            // 剔除系统隐藏文件 / macOS 元数据
            if item.name.isEmpty || item.name == "." || item.name == ".." || item.name == "__MACOSX" || item.name.hasPrefix(".") {
                continue
            }
            if seenPaths.insert(item.id).inserted {
                result.append(item)
            }
        }

        // 目录在前，文件在后，同类按自然标准顺序排列
        result.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return result
    }

    public static func parseRawResponses(data: Data, basePath: String) throws -> [WebDAVFileItem] {
        guard !data.isEmpty else {
            throw WebDAVClientError.invalidXMLResponse("服务器返回空的 XML 数据")
        }
        let delegate = DAVResponseParserDelegate(basePath: basePath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw WebDAVClientError.invalidXMLResponse(parser.parserError?.localizedDescription ?? "XML 语法无效")
        }
        return delegate.items
    }
}

private final class DAVResponseParserDelegate: NSObject, XMLParserDelegate {
    private let normalizedBasePath: String

    private struct PropStatDraft {
        var displayName: String?
        var size: Int64?
        var eTag: String?
        var isDirectory: Bool = false
        var modifiedAt: Date?
        var creationDate: Date?
        var statusLine: String = ""

        var isOKStatus: Bool {
            statusLine.isEmpty || statusLine.contains(" 200")
        }
    }

    private struct ResponseDraft {
        var href: String = ""
        var propStats: [PropStatDraft] = []
    }

    var items: [WebDAVFileItem] = []

    private var stack: [String] = []
    private var currentResponse: ResponseDraft?
    private var currentPropStat: PropStatDraft?
    private var inResourceType = false
    private var textBuffer = ""

    private static let rfc1123Formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    private static let isoFormatterWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatterBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    init(basePath: String) {
        self.normalizedBasePath = WebDAVServerConfig.normalizeBasePath(basePath)
        super.init()
    }

    private func localTagName(_ elementName: String, qualifiedName: String?) -> String {
        let raw = elementName.isEmpty ? (qualifiedName ?? "") : elementName
        if let colon = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: colon)...]).lowercased()
        }
        return raw.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = localTagName(elementName, qualifiedName: qName)
        stack.append(tag)
        textBuffer = ""

        switch tag {
        case "response":
            currentResponse = ResponseDraft()
        case "propstat":
            currentPropStat = PropStatDraft()
        case "resourcetype":
            inResourceType = true
        case "collection", "directory":
            if inResourceType {
                currentPropStat?.isDirectory = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = localTagName(elementName, qualifiedName: qName)
        let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch tag {
        case "href":
            if currentResponse != nil, !stack.contains("prop") {
                currentResponse?.href += text
            }
        case "displayname":
            if currentPropStat != nil, !text.isEmpty {
                currentPropStat?.displayName = text
            }
        case "getcontentlength":
            if currentPropStat != nil, let val = Int64(text) {
                currentPropStat?.size = val
            }
        case "getetag":
            if currentPropStat != nil, !text.isEmpty {
                currentPropStat?.eTag = text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        case "getlastmodified":
            if currentPropStat != nil, let date = parseDate(text) {
                currentPropStat?.modifiedAt = date
            }
        case "creationdate":
            if currentPropStat != nil, let date = parseDate(text) {
                currentPropStat?.creationDate = date
            }
        case "status":
            if currentPropStat != nil, !text.isEmpty {
                currentPropStat?.statusLine = text
            }
        case "resourcetype":
            inResourceType = false
        case "propstat":
            if let ps = currentPropStat {
                currentResponse?.propStats.append(ps)
            }
            currentPropStat = nil
        case "response":
            if let resp = currentResponse, let built = buildFileItem(from: resp) {
                items.append(built)
            }
            currentResponse = nil
        default:
            break
        }

        if !stack.isEmpty {
            stack.removeLast()
        }
        textBuffer = ""
    }

    private func buildFileItem(from draft: ResponseDraft) -> WebDAVFileItem? {
        let rawHref = draft.href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHref.isEmpty else { return nil }

        // 优先合并 HTTP 200 propstat 中的属性
        let okProps = draft.propStats.filter(\.isOKStatus)
        let activeProps = okProps.isEmpty ? draft.propStats : okProps

        var isDir = rawHref.hasSuffix("/")
        var displayName: String?
        var fileSize: Int64 = 0
        var eTag = ""
        var modifiedAt: Date?
        var creationDate: Date?

        for p in activeProps {
            if p.isDirectory { isDir = true }
            if displayName == nil, let dn = p.displayName, !dn.isEmpty { displayName = dn }
            if fileSize == 0, let sz = p.size { fileSize = sz }
            if eTag.isEmpty, let et = p.eTag { eTag = et }
            if modifiedAt == nil, let m = p.modifiedAt { modifiedAt = m }
            if creationDate == nil, let c = p.creationDate { creationDate = c }
        }

        // 解码 href 为相对服务器根的路径（兼容完整 URL 与未编码中文路径）
        var extractedPath: String
        if rawHref.lowercased().hasPrefix("http://") || rawHref.lowercased().hasPrefix("https://") {
            if let url = URL(string: rawHref) {
                extractedPath = url.path
            } else if let schemeSep = rawHref.range(of: "://") {
                let afterHost = rawHref[schemeSep.upperBound...]
                if let firstSlash = afterHost.firstIndex(of: "/") {
                    let tail = String(afterHost[firstSlash...])
                    let noQuery = tail.split(separator: "?", maxSplits: 1).first.map(String.init) ?? tail
                    extractedPath = noQuery.removingPercentEncoding ?? noQuery
                } else {
                    extractedPath = "/"
                }
            } else {
                extractedPath = "/"
            }
        } else {
            let noQuery = rawHref.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawHref
            extractedPath = noQuery.removingPercentEncoding ?? noQuery
        }

        let normHrefPath = WebDAVEndpoint.normalizeRelativePath(extractedPath)
        var relativePath = normHrefPath
        if normalizedBasePath != "/",
           normHrefPath.lowercased().hasPrefix(normalizedBasePath.lowercased()) {
            let tail = String(normHrefPath.dropFirst(normalizedBasePath.count))
            if tail.isEmpty || tail.hasPrefix("/") {
                relativePath = WebDAVEndpoint.normalizeRelativePath(tail)
            }
        }

        let lastSeg = (relativePath as NSString).lastPathComponent
        let resolvedName: String
        if let dn = displayName, !dn.isEmpty, dn != "/" {
            resolvedName = dn
        } else if lastSeg == "/" || lastSeg.isEmpty {
            resolvedName = ""
        } else {
            resolvedName = lastSeg
        }

        return WebDAVFileItem(
            href: rawHref,
            relativePath: relativePath,
            name: resolvedName,
            size: fileSize,
            eTag: eTag,
            isDirectory: isDir,
            modifiedAt: modifiedAt,
            creationDate: creationDate
        )
    }

    private func parseDate(_ raw: String) -> Date? {
        if raw.isEmpty { return nil }
        if let d = Self.rfc1123Formatter.date(from: raw) { return d }
        if let d = Self.isoFormatterWithFrac.date(from: raw) { return d }
        if let d = Self.isoFormatterBasic.date(from: raw) { return d }
        return nil
    }
}
