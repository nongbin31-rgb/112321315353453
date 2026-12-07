import Foundation
import UIKit

public enum RemotePCUpscalerError: LocalizedError {
    case notConfigured
    case offline(String)
    case unauthorized
    case serverError(String)
    case invalidImageResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置电脑显卡算力地址，请在设置中填写电脑 IP 或从 WebDAV 带出"
        case let .offline(detail):
            return "电脑超分服务暂不可达（\(detail)）"
        case .unauthorized:
            return "电脑超分服务 Token 校验失败（HTTP 401）"
        case let .serverError(detail):
            return "电脑端显卡推理出错：\(detail)"
        case .invalidImageResponse:
            return "电脑端返回的超分图像解码失败"
        }
    }
}

/// 原子一次性 Continuation 盒子，确保 Swift Task 取消时立刻切断 URLSessionDataTask 并触发服务端断连即弃
private final class CancellableRemoteDataTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var task: URLSessionDataTask?
    private var finished = false

    func attach(continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>, task: URLSessionDataTask) {
        var shouldCancelTask = false
        lock.lock()
        if finished {
            shouldCancelTask = true
        } else {
            self.continuation = continuation
            self.task = task
        }
        lock.unlock()

        if shouldCancelTask {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func finish(with result: Result<(Data, HTTPURLResponse), Error>) {
        var contToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        lock.lock()
        if !finished {
            finished = true
            contToResume = continuation
            continuation = nil
            task = nil
        }
        lock.unlock()
        contToResume?.resume(with: result)
    }

    func cancel() {
        var taskToCancel: URLSessionDataTask?
        var contToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        lock.lock()
        if !finished {
            finished = true
            taskToCancel = task
            contToResume = continuation
            task = nil
            continuation = nil
        }
        lock.unlock()
        taskToCancel?.cancel()
        contToResume?.resume(throwing: CancellationError())
    }
}

/// 远程 PC 显卡算力超分服务客户端（双模传输 + 内网/公网自动容灾 + 离线无缝降级）
public final class RemotePCUpscalerService: @unchecked Sendable {
    public static let shared = RemotePCUpscalerService()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60.0
        cfg.timeoutIntervalForResource = 90.0
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private init() {}

    /// 供后台多页接力预载判定：已配置电脑地址且当前不在离线冷却期内
    public static func isReadyForBackgroundPreload() -> Bool {
        let endpoint = RemotePCUpscalerRegistrySnapshot.endpointConfig()
        guard endpoint.isConfigured else { return false }
        return !RemotePCUpscalerRegistrySnapshot.isInOfflineCooldown()
    }

    /// 执行一次远程超分（优先 WebDAV 同机 0 上传直读，未命中则无损转发原图字节流；不可达时按配置优雅降级）
    public func enhance(
        image: UIImage,
        pageKey: String,
        config: ImageUpscalerConfig,
        priority: Int = 0,
        oversizePixelCostThreshold: Int? = nil,
        shouldDecodeOversize: (@Sendable () -> Bool)? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> (
        image: UIImage,
        appliedModel: ImageUpscalerModel,
        notice: String?,
        rawEncodedData: Data?,
        didSkipDecode: Bool
    ) {
        try Task.checkCancellation()

        let origSize = Self.pixelDimensions(of: image)
        let scale = max(1, config.outputScaleFactor)
        let maxLongEdge = config.bypassSizeLimit
            ? min(ImageUpscalerConfig.hardMaxOutputDimension, max(config.remotePC.maxOutputLongEdge, 8192))
            : config.remotePC.maxOutputLongEdge
        let maxPixels = config.bypassSizeLimit
            ? ImageUpscalerConfig.hardMaxOutputPixelCount
            : ImageUpscalerConfig.maxOutputPixelCountThreshold

        // 仅校验证明手机能安全解码目标图（不扣本地核心模型百 MB 显存，也不因退后台阻止收图）
        let isVerticalStrip = origSize.width > 0 && origSize.height >= origSize.width * 2
        let safeScale: Int
        if isVerticalStrip {
            let maxWidth = max(1600, min(maxLongEdge, 3200))
            let byWidth = maxWidth / max(1, origSize.width)
            let byHardHeight = ImageUpscalerConfig.hardMaxOutputDimension / max(1, origSize.height)
            safeScale = max(1, min(scale, min(byWidth, byHardHeight)))
        } else {
            let predictedOutW = min(origSize.width * scale, maxLongEdge)
            let predictedOutH = min(origSize.height * scale, maxLongEdge)
            safeScale = max(1, min(scale, max(1, max(predictedOutW / max(1, origSize.width), predictedOutH / max(1, origSize.height)))))
        }
        _ = try UpscalerRuntimeGuard.shared.validateMemoryAndDimensions(
            width: origSize.width,
            height: origSize.height,
            scale: safeScale,
            bypassSizeLimit: config.bypassSizeLimit,
            workingOverheadBytes: 24 * 1024 * 1024
        )

        let isBackgroundPreload = priority > 0

        let endpoint = RemotePCUpscalerRegistrySnapshot.endpointConfig()
        guard endpoint.isConfigured else {
            if !isBackgroundPreload && config.remotePC.offlineFallback == .fallbackLocalEngine {
                let fb = try await runLocalFallback(
                    image: image,
                    bypassSizeLimit: config.bypassSizeLimit,
                    reason: "未配置电脑地址",
                    progress: progress
                )
                return (fb.image, fb.appliedModel, fb.notice, fb.rawEncodedData, false)
            }
            throw RemotePCUpscalerError.notConfigured
        }

        // 若刚刚发现电脑关机/失联且处于冷却期：前台按偏好零等待切端侧，后台预载直接暂停不耗手机算力
        if RemotePCUpscalerRegistrySnapshot.isInOfflineCooldown() {
            if !isBackgroundPreload && config.remotePC.offlineFallback == .fallbackLocalEngine {
                let fb = try await runLocalFallback(
                    image: image,
                    bypassSizeLimit: config.bypassSizeLimit,
                    reason: "电脑离线，已启用端侧替补",
                    progress: progress
                )
                return (fb.image, fb.appliedModel, fb.notice, fb.rawEncodedData, false)
            }
            throw RemotePCUpscalerError.offline("电脑处于离线冷却期")
        }

        progress?(priority == 0 ? "电脑显卡推理中..." : "预载排队...")

        do {
            let responsePair: (data: Data, http: HTTPURLResponse, usedPublic: Bool)

            // Mode A：同机 WebDAV 硬盘零上行直读（仅传路径 + ZIP 条目名）
            if WebDAVURLCodec.isWebDAVURL(pageKey),
               RemotePCUpscalerRegistrySnapshot.isDavRootLikelyConfigured(),
               Self.buildDavPayload(
                   pageKey: pageKey,
                   config: config,
                   priority: priority,
                   maxLongEdge: maxLongEdge,
                   maxPixels: maxPixels,
                   resolvedFormat: Self.resolvedOutputFormat(config.remotePC.outputFormat, isPublic: false)
               ) != nil {
                let (davData, davResp, usedPub) = try await requestWithFailover(
                    endpoint: endpoint,
                    path: "/v1/upscale-dav",
                    method: "POST",
                    headers: ["Content-Type": "application/json; charset=utf-8"],
                    body: nil,
                    timeout: 90.0,
                    bodyProvider: { isPublic in
                        let fmt = Self.resolvedOutputFormat(config.remotePC.outputFormat, isPublic: isPublic)
                        return Self.buildDavPayload(
                            pageKey: pageKey,
                            config: config,
                            priority: priority,
                            maxLongEdge: maxLongEdge,
                            maxPixels: maxPixels,
                            resolvedFormat: fmt
                        )
                    }
                )
                if davResp.statusCode == 200 {
                    responsePair = (davData, davResp, usedPub)
                } else if davResp.statusCode == 404 {
                    // 磁盘目录未匹配或另一台 NAS 的 WebDAV：自动透明切 Mode B 上传原图字节
                    responsePair = try await uploadBytesForUpscale(
                        image: image,
                        pageKey: pageKey,
                        endpoint: endpoint,
                        config: config,
                        priority: priority,
                        maxLongEdge: maxLongEdge,
                        maxPixels: maxPixels
                    )
                } else {
                    try Self.throwForUnexpectedHTTP(statusCode: davResp.statusCode, data: davData)
                    fatalError("Unreachable")
                }
            } else {
                // Mode B：在线图源 / 本地漫画原图原始字节直传
                responsePair = try await uploadBytesForUpscale(
                    image: image,
                    pageKey: pageKey,
                    endpoint: endpoint,
                    config: config,
                    priority: priority,
                    maxLongEdge: maxLongEdge,
                    maxPixels: maxPixels
                )
            }

            try Task.checkCancellation()
            RemotePCUpscalerRegistrySnapshot.clearOfflineCooldown()

            let notice = Self.formatCompletionNotice(http: responsePair.http, usedPublic: responsePair.usedPublic)

            // 后台纯预载且结果体积超过手机内存 L1 单图上限时，直接跳过百兆位图解码，由管线零重编码直接落盘
            if isBackgroundPreload,
               let threshold = oversizePixelCostThreshold,
               shouldDecodeOversize?() != true,
               let probed = OnlineImageLoader.probeImageHeaderSize(from: responsePair.data) {
                let estimatedRGBA = Int(probed.width * probed.height * 4)
                if estimatedRGBA > threshold {
                    return (image, .remotePC, notice, responsePair.data, true)
                }
            }

            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    guard let img = UIImage(data: responsePair.data) else { return nil }
                    return img.preparingForDisplay() ?? img
                }
            }.value

            try Task.checkCancellation()
            guard let finalImage = decoded else {
                throw RemotePCUpscalerError.invalidImageResponse
            }

            return (finalImage, .remotePC, notice, responsePair.data, false)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 若属于网络离线/超时类错误，连续失败达到阈值再进入冷却；仅前台页按用户偏好降级，后台预载绝不偷跑端侧模型
            if Self.isConnectivityError(error) {
                RemotePCUpscalerRegistrySnapshot.recordOfflineFailure(threshold: 2, cooldownSeconds: 10.0)
                if !isBackgroundPreload && config.remotePC.offlineFallback == .fallbackLocalEngine {
                    let fb = try await runLocalFallback(
                        image: image,
                        bypassSizeLimit: config.bypassSizeLimit,
                        reason: "电脑未开机/断连，已切端侧",
                        progress: progress
                    )
                    return (fb.image, fb.appliedModel, fb.notice, fb.rawEncodedData, false)
                }
            }
            throw error
        }
    }

    // MARK: - JSON 接口封装（供 Store 探活与拉取模型）

    public func requestJSONData(
        path: String,
        method: String = "GET",
        timeout: TimeInterval = 5.0
    ) async throws -> (Data, Bool) {
        let endpoint = RemotePCUpscalerRegistrySnapshot.endpointConfig()
        guard endpoint.isConfigured else {
            throw RemotePCUpscalerError.notConfigured
        }
        let (data, http, usedPublic) = try await requestWithFailover(
            endpoint: endpoint,
            path: path,
            method: method,
            headers: [:],
            body: nil,
            timeout: timeout
        )
        if !(200...299).contains(http.statusCode) {
            try Self.throwForUnexpectedHTTP(statusCode: http.statusCode, data: data)
        }
        return (data, usedPublic)
    }

    // MARK: - Mode A / Mode B 传输实现

    private func uploadBytesForUpscale(
        image: UIImage,
        pageKey: String,
        endpoint: RemotePCEndpointConfig,
        config: ImageUpscalerConfig,
        priority: Int,
        maxLongEdge: Int,
        maxPixels: Int
    ) async throws -> (Data, HTTPURLResponse, Bool) {
        let uploadBytes: Data = try await Task.detached(priority: .userInitiated) {
            // 1. 优先直接读取未重编码的落盘原始文件字节（WebP/JPG 原样传给电脑显卡）
            if !pageKey.isEmpty,
               let diskURL = OnlineImageLoader.shared.cachedDiskFileURL(for: pageKey),
               let raw = try? Data(contentsOf: diskURL),
               !raw.isEmpty {
                return raw
            }
            // 2. 本地 CBZ/ZIP 漫画直接从压缩包提取原图字节流，免去解码再重压 JPEG 损失
            if pageKey.hasPrefix("localmanga://"),
               let rawLocal = LocalMangaLibraryManager.shared.extractRawImageData(for: pageKey),
               !rawLocal.isEmpty {
                return rawLocal
            }
            return autoreleasepool {
                if let jpeg = image.jpegData(compressionQuality: 0.94) {
                    return jpeg
                }
                return image.pngData() ?? Data()
            }
        }.value

        guard !uploadBytes.isEmpty else {
            throw RemotePCUpscalerError.serverError("无法提取原图数据")
        }

        try Task.checkCancellation()

        var baseHeaders: [String: String] = [
            "Content-Type": "application/octet-stream",
            "X-Priority": String(priority),
            "X-Auto-Route-BW": config.remotePC.autoRouteBW ? "1" : "0",
            "X-Ink-Enhance": config.remotePC.inkEnhance ? "1" : "0",
            "X-Output-Quality": String(config.remotePC.outputQuality),
            "X-Max-Long-Edge": String(maxLongEdge),
            "X-Max-Pixels": String(maxPixels),
            "X-Target-Scale-Mode": config.remotePC.outputScaleMode.rawValue,
            "X-Strip-Protect": "1",
        ]
        if let encodedModel = config.remotePC.modelID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           !config.remotePC.modelID.isEmpty {
            baseHeaders["X-Model-Id"] = encodedModel
        }
        if let encodedBW = config.remotePC.bwModelID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           !config.remotePC.bwModelID.isEmpty {
            baseHeaders["X-BW-Model-Id"] = encodedBW
        }

        let (data, resp, usedPublic) = try await requestWithFailover(
            endpoint: endpoint,
            path: "/v1/upscale",
            method: "POST",
            headers: baseHeaders,
            body: uploadBytes,
            timeout: 90.0,
            headersProvider: { isPublic in
                var h = baseHeaders
                h["X-Output-Format"] = Self.resolvedOutputFormat(config.remotePC.outputFormat, isPublic: isPublic)
                return h
            }
        )
        if !(200...299).contains(resp.statusCode) {
            try Self.throwForUnexpectedHTTP(statusCode: resp.statusCode, data: data)
        }
        return (data, resp, usedPublic)
    }

    private static func resolvedOutputFormat(_ format: RemotePCOutputFormat, isPublic: Bool) -> String {
        switch format {
        case .auto:
            return isPublic ? "webp" : "jpeg"
        case .webp:
            return "webp"
        case .jpeg:
            return "jpeg"
        }
    }

    private static func buildDavPayload(
        pageKey: String,
        config: ImageUpscalerConfig,
        priority: Int,
        maxLongEdge: Int,
        maxPixels: Int,
        resolvedFormat: String
    ) -> Data? {
        var remotePath: String?
        var zipEntry: String?

        if let zipTarget = WebDAVURLCodec.parseZipEntryURL(pageKey) {
            remotePath = zipTarget.archivePath
            zipEntry = zipTarget.entry.path
        } else if let imgTarget = WebDAVURLCodec.parseImageURL(pageKey) {
            remotePath = imgTarget.remotePath
            zipEntry = nil
        }

        guard let finalPath = remotePath, !finalPath.isEmpty else {
            return nil
        }

        var dict: [String: Any] = [
            "remotePath": finalPath,
            "model": config.remotePC.modelID,
            "bwModel": config.remotePC.bwModelID,
            "autoRouteBW": config.remotePC.autoRouteBW,
            "inkEnhance": config.remotePC.inkEnhance,
            "format": resolvedFormat,
            "quality": config.remotePC.outputQuality,
            "maxLongEdge": maxLongEdge,
            "maxPixels": maxPixels,
            "priority": priority,
            "scaleMode": config.remotePC.outputScaleMode.rawValue,
            "stripProtect": true,
        ]
        if let zipEntry {
            dict["zipEntry"] = zipEntry
        }
        return try? JSONSerialization.data(withJSONObject: dict)
    }

    // MARK: - 双地址容灾请求（内网优先 + 公网回退 + 可瞬时取消）

    private func requestWithFailover(
        endpoint: RemotePCEndpointConfig,
        path: String,
        method: String,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval,
        headersProvider: ((_ isPublic: Bool) -> [String: String])? = nil,
        bodyProvider: ((_ isPublic: Bool) -> Data?)? = nil
    ) async throws -> (Data, HTTPURLResponse, Bool) {
        let primary = endpoint.primaryBaseURLString
        let publicAddr = endpoint.publicBaseURLString
        let preferPublic = RemotePCUpscalerRegistrySnapshot.isUsingPublic() && (publicAddr != nil)

        let attempts: [(base: String, isPublic: Bool)]
        if preferPublic, let pub = publicAddr {
            if let pri = primary, pri != pub {
                attempts = [(pub, true), (pri, false)]
            } else {
                attempts = [(pub, true)]
            }
        } else if let pri = primary {
            if let pub = publicAddr, pub != pri {
                attempts = [(pri, false), (pub, true)]
            } else {
                attempts = [(pri, false)]
            }
        } else if let pub = publicAddr {
            attempts = [(pub, true)]
        } else {
            throw RemotePCUpscalerError.notConfigured
        }

        var lastConnectivityError: Error?
        for idx in attempts.indices {
            try Task.checkCancellation()
            let candidate = attempts[idx]
            guard let url = URL(string: candidate.base + path) else { continue }

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = timeout
            req.httpBody = bodyProvider?(candidate.isPublic) ?? body
            let resolvedHeaders = headersProvider?(candidate.isPublic) ?? headers
            for (k, v) in resolvedHeaders {
                req.setValue(v, forHTTPHeaderField: k)
            }
            let trimmedToken = endpoint.token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedToken.isEmpty {
                req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (data, http) = try await executeCancellableRequest(req)
                RemotePCUpscalerRegistrySnapshot.setUsingPublic(candidate.isPublic)
                return (data, http, candidate.isPublic)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Self.isConnectivityError(error) && idx + 1 < attempts.count {
                    lastConnectivityError = error
                    continue
                }
                if Self.isConnectivityError(error) {
                    throw RemotePCUpscalerError.offline(error.localizedDescription)
                }
                throw error
            }
        }

        throw RemotePCUpscalerError.offline(lastConnectivityError?.localizedDescription ?? "无法连接到电脑主机")
    }

    private func executeCancellableRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = CancellableRemoteDataTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let dataTask = self.session.dataTask(with: request) { data, response, error in
                    if let error {
                        if (error as NSError).code == NSURLErrorCancelled {
                            box.finish(with: .failure(CancellationError()))
                        } else {
                            box.finish(with: .failure(error))
                        }
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        box.finish(with: .failure(RemotePCUpscalerError.offline("无效 HTTP 响应")))
                        return
                    }
                    box.finish(with: .success((data ?? Data(), http)))
                }
                box.attach(continuation: continuation, task: dataTask)
            }
        } onCancel: {
            box.cancel()
        }
    }

    // MARK: - 离线平滑降级

    private func runLocalFallback(
        image: UIImage,
        bypassSizeLimit: Bool,
        reason: String,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> (image: UIImage, appliedModel: ImageUpscalerModel, notice: String?, rawEncodedData: Data?) {
        guard UpscalerRuntimeGuard.shared.isGPUExecutionPermitted else {
            throw CancellationError()
        }

        let fallbackProgress: (@Sendable (String) -> Void)? = progress.map { cb in
            { pct in cb("端侧替补 \(pct)") }
        }
        progress?("端侧替补中...")

        // 若本地已下载极速 SPAN 模型，优先使用，画质最好
        let preferredLocalIDs = ["span_illustration_v3_denoise", "span_modern_anime_2x", "span_illustration_v3_detail"]
        for localID in preferredLocalIDs {
            if FlagshipUpscalerModelRegistrySnapshot.installedRecord(for: localID) != nil {
                let fallbackImg = try await UniversalCoreMLUpscalerService.shared.enhance(
                    image: image,
                    modelID: localID,
                    bypassSizeLimit: bypassSizeLimit,
                    progress: fallbackProgress
                )
                return (fallbackImg, .flagshipCoreML, reason, nil)
            }
        }

        // 否则瞬切内置 Anime4K Metal 实时渲染
        let fallbackImg = try await Anime4kService.shared.enhance(
            image: image,
            config: Anime4kConfig(preset: .AAFast),
            bypassSizeLimit: bypassSizeLimit,
            progress: fallbackProgress
        )
        return (fallbackImg, .anime4k, reason, nil)
    }

    // MARK: - 辅助工具

    private static func formatCompletionNotice(http: HTTPURLResponse, usedPublic: Bool) -> String? {
        var parts: [String] = []
        if let rawModel = http.value(forHTTPHeaderField: "X-Applied-Model"),
           let decodedModel = rawModel.removingPercentEncoding,
           !decodedModel.isEmpty {
            parts.append(decodedModel)
        }
        if let rawScaleMode = http.value(forHTTPHeaderField: "X-Scale-Mode"),
           let mode = RemotePCOutputScaleMode(rawValue: rawScaleMode),
           mode != .native {
            parts.append(mode.shortName)
        }
        if http.value(forHTTPHeaderField: "X-Direct-Disk-Read") == "1" {
            parts.append("硬盘直读")
        }
        if usedPublic {
            parts.append("公网回退")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func throwForUnexpectedHTTP(statusCode: Int, data: Data) throws -> Never {
        if statusCode == 401 || statusCode == 403 {
            throw RemotePCUpscalerError.unauthorized
        }
        var msg = "HTTP \(statusCode)"
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? String, !err.isEmpty {
            msg = err
        }
        throw RemotePCUpscalerError.serverError(msg)
    }

    private static func isConnectivityError(_ error: Error) -> Bool {
        if let pcErr = error as? RemotePCUpscalerError {
            if case .offline = pcErr { return true }
            return false
        }
        let nsErr = error as NSError
        guard nsErr.domain == NSURLErrorDomain else { return false }
        let code = nsErr.code
        return code == NSURLErrorTimedOut
            || code == NSURLErrorCannotConnectToHost
            || code == NSURLErrorCannotFindHost
            || code == NSURLErrorNetworkConnectionLost
            || code == NSURLErrorNotConnectedToInternet
            || code == NSURLErrorDNSLookupFailed
    }

    private static func pixelDimensions(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return (cg.height, cg.width)
            default:
                return (cg.width, cg.height)
            }
        }
        return (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
    }
}
