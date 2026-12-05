import Foundation

// MARK: - 电脑端响应模型

public struct RemotePCModelDescriptor: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let relPath: String
    public let sizeMB: Double
    public let scale: Int
    public let architecture: String
    public let isBWRecommended: Bool
    public let loadedInVRAM: Bool

    public init(
        id: String,
        name: String,
        relPath: String = "",
        sizeMB: Double = 0,
        scale: Int = 2,
        architecture: String = "PyTorch",
        isBWRecommended: Bool = false,
        loadedInVRAM: Bool = false
    ) {
        self.id = id
        self.name = name
        self.relPath = relPath
        self.sizeMB = sizeMB
        self.scale = max(1, min(scale, 4))
        self.architecture = architecture
        self.isBWRecommended = isBWRecommended
        self.loadedInVRAM = loadedInVRAM
    }
}

public struct RemotePCHealthStatus: Codable, Equatable, Sendable {
    public let ok: Bool
    public let serverVersion: String
    public let gpu: String
    public let cudaAvailable: Bool
    public let spandrelAvailable: Bool
    public let vramTotalMB: Int
    public let vramFreeMB: Int
    public let loadedModels: [String]
    public let modelCount: Int
    public let queueDepth: Int
    public let davRootConfigured: Bool
    public let lanIPs: [String]

    public var latencyMs: Int? = nil

    private enum CodingKeys: String, CodingKey {
        case ok, serverVersion, gpu, cudaAvailable, spandrelAvailable
        case vramTotalMB, vramFreeMB, loadedModels, modelCount
        case queueDepth, davRootConfigured, lanIPs
    }
}

public struct RemotePCEndpointConfig: Codable, Equatable, Hashable, Sendable {
    public var displayName: String
    public var scheme: String
    public var host: String
    public var port: Int
    public var token: String

    // 公网 / 内网穿透自动回退地址
    public var hasPublicAddress: Bool
    public var publicScheme: String
    public var publicHost: String
    public var publicPort: Int

    public var linkedWebDAVServerID: String

    public init(
        displayName: String = "我的电脑显卡",
        scheme: String = "http",
        host: String = "",
        port: Int = 9090,
        token: String = "",
        hasPublicAddress: Bool = false,
        publicScheme: String = "https",
        publicHost: String = "",
        publicPort: Int = 443,
        linkedWebDAVServerID: String = ""
    ) {
        self.displayName = displayName
        self.scheme = scheme
        self.host = host
        self.port = port
        self.token = token
        self.hasPublicAddress = hasPublicAddress
        self.publicScheme = publicScheme
        self.publicHost = publicHost
        self.publicPort = publicPort
        self.linkedWebDAVServerID = linkedWebDAVServerID
    }

    public var isConfigured: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (hasPublicAddress && !publicHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    public var primaryBaseURLString: String? {
        Self.buildBaseURLString(scheme: scheme, host: host, port: port)
    }

    public var publicBaseURLString: String? {
        guard hasPublicAddress else { return nil }
        return Self.buildBaseURLString(scheme: publicScheme, host: publicHost, port: publicPort)
    }

    public var summaryAddress: String {
        if let p = primaryBaseURLString {
            return p
        }
        if let pub = publicBaseURLString {
            return pub
        }
        return "未设置电脑地址"
    }

    private static func buildBaseURLString(scheme: String, host: String, port: Int) -> String? {
        var cleanedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedHost.isEmpty else { return nil }
        if cleanedHost.hasPrefix("http://") {
            cleanedHost = String(cleanedHost.dropFirst("http://".count))
        } else if cleanedHost.hasPrefix("https://") {
            cleanedHost = String(cleanedHost.dropFirst("https://".count))
        }
        if let slashIdx = cleanedHost.firstIndex(of: "/") {
            cleanedHost = String(cleanedHost[..<slashIdx])
        }
        let cleanScheme = scheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "https" ? "https" : "http"
        let validPort = (1...65535).contains(port) ? port : (cleanScheme == "https" ? 443 : 9090)
        if (cleanScheme == "http" && validPort == 80) || (cleanScheme == "https" && validPort == 443) {
            return "\(cleanScheme)://\(cleanedHost)"
        }
        return "\(cleanScheme)://\(cleanedHost):\(validPort)"
    }
}

// MARK: - 线程安全只读快照（脱离 @MainActor 供后台流水线零阻塞访问）

public enum RemotePCUpscalerRegistrySnapshot {
    private static let lock = NSLock()
    private static var _endpoint = RemotePCEndpointConfig()
    private static var _models: [RemotePCModelDescriptor] = []
    private static var _usingPublic = false
    private static var _davRootConfigured = true
    private static var _offlineCooldownUntil: Date? = nil
    private static var _consecutiveOfflineFailures: Int = 0

    static func update(
        endpoint: RemotePCEndpointConfig,
        models: [RemotePCModelDescriptor],
        davRootConfigured: Bool? = nil
    ) {
        lock.lock()
        _endpoint = endpoint
        _models = models
        if let davRootConfigured {
            _davRootConfigured = davRootConfigured
        }
        lock.unlock()
    }

    public static func endpointConfig() -> RemotePCEndpointConfig {
        lock.lock()
        let v = _endpoint
        lock.unlock()
        return v
    }

    public static func modelsList() -> [RemotePCModelDescriptor] {
        lock.lock()
        let v = _models
        lock.unlock()
        return v
    }

    public static func model(for id: String) -> RemotePCModelDescriptor? {
        lock.lock()
        let list = _models
        lock.unlock()
        if id.isEmpty {
            return list.first
        }
        return list.first(where: { $0.id == id || $0.name == id })
    }

    public static func scaleFactor(for modelID: String) -> Int {
        if let desc = model(for: modelID) {
            return desc.scale
        }
        let lower = modelID.lowercased()
        if lower.contains("4x") || lower.contains("x4") { return 4 }
        if lower.contains("3x") || lower.contains("x3") { return 3 }
        if lower.contains("1x") || lower.contains("x1") { return 1 }
        return 2
    }

    public static func shortDisplayName(for modelID: String) -> String {
        if let desc = model(for: modelID) {
            return desc.name
        }
        return modelID.isEmpty ? "自动选择模型" : modelID
    }

    public static func isUsingPublic() -> Bool {
        lock.lock()
        let v = _usingPublic
        lock.unlock()
        return v
    }

    public static func setUsingPublic(_ flag: Bool) {
        lock.lock()
        _usingPublic = flag
        lock.unlock()
    }

    public static func isDavRootLikelyConfigured() -> Bool {
        lock.lock()
        let v = _davRootConfigured
        lock.unlock()
        return v
    }

    public static func isInOfflineCooldown() -> Bool {
        lock.lock()
        let until = _offlineCooldownUntil
        lock.unlock()
        if let until {
            return Date() < until
        }
        return false
    }

    public static func markOfflineCooldown(seconds: TimeInterval = 10.0) {
        lock.lock()
        _offlineCooldownUntil = Date().addingTimeInterval(seconds)
        lock.unlock()
    }

    /// 连续达到失败阈值才进入冷却期，避免偶发单帧波动误锁后续页
    @discardableResult
    public static func recordOfflineFailure(threshold: Int = 2, cooldownSeconds: TimeInterval = 10.0) -> Bool {
        lock.lock()
        _consecutiveOfflineFailures += 1
        let triggered = _consecutiveOfflineFailures >= max(1, threshold)
        if triggered {
            _offlineCooldownUntil = Date().addingTimeInterval(cooldownSeconds)
        }
        lock.unlock()
        return triggered
    }

    public static func clearOfflineCooldown() {
        lock.lock()
        _consecutiveOfflineFailures = 0
        _offlineCooldownUntil = nil
        lock.unlock()
    }
}

// MARK: - 主配置与状态仓库

@MainActor
public final class RemotePCUpscalerStore: ObservableObject {
    public static let shared = RemotePCUpscalerStore()

    private static let endpointStorageKey = "keda_remote_pc_upscaler_endpoint_v1"
    private static let cachedModelsStorageKey = "keda_remote_pc_upscaler_models_v1"

    @Published public var endpoint: RemotePCEndpointConfig {
        didSet {
            Self.persistEndpoint(endpoint)
            RemotePCUpscalerRegistrySnapshot.clearOfflineCooldown()
            RemotePCUpscalerRegistrySnapshot.setUsingPublic(false)
            syncSnapshot()
        }
    }

    @Published public private(set) var models: [RemotePCModelDescriptor] = []
    @Published public private(set) var healthStatus: RemotePCHealthStatus? = nil
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastErrorMessage: String? = nil
    @Published public private(set) var lastCheckedAt: Date? = nil
    @Published public private(set) var isUsingPublicAddress: Bool = false

    private init() {
        self.endpoint = Self.loadEndpoint()
        self.models = Self.loadCachedModels()
        syncSnapshot()
    }

    public func syncSnapshot(davRootConfigured: Bool? = nil) {
        RemotePCUpscalerRegistrySnapshot.update(
            endpoint: endpoint,
            models: models,
            davRootConfigured: davRootConfigured
        )
    }

    /// 从已添加的 WebDAV 服务器一键同步内网/公网地址（端口设为 9090）
    public func importFromWebDAVServer(_ server: WebDAVServerConfig, serverPort: Int = 9090) {
        var next = endpoint
        next.displayName = server.name.isEmpty ? "我的电脑显卡" : "\(server.name) · 显卡"
        next.scheme = server.scheme.lowercased() == "https" ? "https" : "http"
        next.host = server.host
        next.port = serverPort
        next.hasPublicAddress = server.hasPublicAddress && !server.publicHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        next.publicScheme = server.publicScheme
        next.publicHost = server.publicHost
        // 避免与公网 WebDAV 端口冲突；若原端口是 90/5244/5005 则默认设为 9090，用户可再改
        if server.publicPort == 90 || server.publicPort == 5244 || server.publicPort == 5005 {
            next.publicPort = serverPort
        } else {
            next.publicPort = server.publicPort
        }
        next.linkedWebDAVServerID = server.id
        endpoint = next
    }

    /// 连接测试并拉取电脑端显卡信息与 chaiNNer 模型列表
    public func refreshHealthAndModels(rescan: Bool = true) async {
        guard endpoint.isConfigured else {
            lastErrorMessage = "请先填写电脑局域网 IP 或绑定 WebDAV 主机"
            healthStatus = nil
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        lastErrorMessage = nil
        defer { isRefreshing = false }

        RemotePCUpscalerRegistrySnapshot.clearOfflineCooldown()

        do {
            let start = CFAbsoluteTimeGetCurrent()
            let (healthData, usedPublic) = try await RemotePCUpscalerService.shared.requestJSONData(
                path: "/v1/health",
                method: "GET",
                timeout: 4.5
            )
            let latencyMs = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
            var decodedHealth = try JSONDecoder().decode(RemotePCHealthStatus.self, from: healthData)
            decodedHealth.latencyMs = latencyMs

            struct ModelsEnvelope: Decodable {
                let models: [RemotePCModelDescriptor]
            }
            let modelsPath = rescan ? "/v1/models?rescan=1" : "/v1/models"
            let (modelsData, _) = try await RemotePCUpscalerService.shared.requestJSONData(
                path: modelsPath,
                method: "GET",
                timeout: 8.0
            )
            let envelope = try JSONDecoder().decode(ModelsEnvelope.self, from: modelsData)

            self.healthStatus = decodedHealth
            self.models = envelope.models
            self.isUsingPublicAddress = usedPublic
            self.lastCheckedAt = Date()
            self.lastErrorMessage = nil
            Self.persistCachedModels(envelope.models)
            syncSnapshot(davRootConfigured: decodedHealth.davRootConfigured)
        } catch {
            self.healthStatus = nil
            self.lastCheckedAt = Date()
            self.lastErrorMessage = error.localizedDescription
        }
    }

    public func releasePCVRAMCache() async {
        do {
            _ = try await RemotePCUpscalerService.shared.requestJSONData(
                path: "/v1/vram/clear",
                method: "POST",
                timeout: 5.0
            )
            await refreshHealthAndModels(rescan: false)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 持久化

    private static func persistEndpoint(_ cfg: RemotePCEndpointConfig) {
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: endpointStorageKey)
        }
    }

    private static func loadEndpoint() -> RemotePCEndpointConfig {
        if let data = UserDefaults.standard.data(forKey: endpointStorageKey),
           let cfg = try? JSONDecoder().decode(RemotePCEndpointConfig.self, from: data) {
            return cfg
        }
        return RemotePCEndpointConfig()
    }

    private static func persistCachedModels(_ list: [RemotePCModelDescriptor]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: cachedModelsStorageKey)
        }
    }

    private static func loadCachedModels() -> [RemotePCModelDescriptor] {
        if let data = UserDefaults.standard.data(forKey: cachedModelsStorageKey),
           let list = try? JSONDecoder().decode([RemotePCModelDescriptor].self, from: data) {
            return list
        }
        return []
    }
}
