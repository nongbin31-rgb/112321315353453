import Foundation

/// 线程安全后台镜像盒（脱离 @MainActor 隔离，供后台 actor 零阻塞读写服务器配置与公网回退标记）
private final class WebDAVMirrorBox: @unchecked Sendable {
    static let shared = WebDAVMirrorBox()

    private let lock = NSLock()
    private var mirroredServers: [String: WebDAVServerConfig] = [:]
    private var usingPublicMap: [String: Bool] = [:]

    func config(for serverID: String) -> WebDAVServerConfig? {
        lock.lock()
        let v = mirroredServers[serverID]
        lock.unlock()
        return v
    }

    func update(servers: [WebDAVServerConfig]) {
        let map = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        lock.lock()
        mirroredServers = map
        lock.unlock()
    }

    func isUsingPublic(for serverID: String) -> Bool {
        lock.lock()
        let v = usingPublicMap[serverID] ?? false
        lock.unlock()
        return v
    }

    func setUsingPublic(_ isPublic: Bool, for serverID: String) {
        lock.lock()
        usingPublicMap[serverID] = isPublic
        lock.unlock()
    }
}

/// WebDAV 服务器配置全局管理仓库（UI 响应式订阅 + 后台线程安全即时读取）
@MainActor
public final class WebDAVServerStore: ObservableObject {
    public static let shared = WebDAVServerStore()

    @Published public private(set) var servers: [WebDAVServerConfig] = []

    /// 记录各服务器当前是否处于「公网地址回退」状态（运行态提示）
    @Published public private(set) var activePublicServerIDs: Set<String> = []

    private static let storageKey = "keda_online_webdav_servers_v1"

    private weak var boundStore: AppStore?

    private init() {
        let loaded = Self.loadPersistedServers()
        self.servers = loaded
        Self.updateMirror(servers: loaded)
    }

    public func bind(to store: AppStore) {
        self.boundStore = store
        syncToAppStore(store)
    }

    public func server(for id: String) -> WebDAVServerConfig? {
        servers.first(where: { $0.id == id })
    }

    public func upsert(_ config: WebDAVServerConfig) {
        var next = servers
        if let idx = next.firstIndex(where: { $0.id == config.id }) {
            next[idx] = config
        } else {
            next.append(config)
        }
        servers = next
        Self.updateMirror(servers: next)
        Self.persistServers(next)

        // 重置运行态回退状态以便优先尝试新配置的主地址
        setUsingPublicAddress(false, for: config.id)

        if let boundStore {
            syncToAppStore(boundStore)
        }
    }

    public func delete(serverID: String) {
        var next = servers
        next.removeAll { $0.id == serverID }
        servers = next
        Self.updateMirror(servers: next)
        Self.persistServers(next)
        setUsingPublicAddress(false, for: serverID)

        if let boundStore {
            let sourceID = WebDAVServerConfig.mangaSourceID(for: serverID)
            boundStore.removeSource(id: sourceID)
        }
    }

    public func delete(fromMangaSourceID sourceID: String) {
        guard let serverID = WebDAVServerConfig.serverID(fromMangaSourceID: sourceID) else { return }
        delete(serverID: serverID)
    }

    public func syncToAppStore(_ store: AppStore) {
        let existingMap = Dictionary(
            uniqueKeysWithValues: store.sources.filter { $0.kind == .webdav }.map { ($0.id, $0) }
        )

        var updatedSources = store.sources.filter { $0.kind != .webdav }

        // 只保留仍然存在的 WebDAV 源，按现有相对位置先更新，再追加新添加的
        var reconstructed: [MangaSourceConfig] = []
        var handledIDs = Set<String>()

        for oldSource in store.sources {
            if oldSource.kind != .webdav {
                reconstructed.append(oldSource)
            } else if let sid = WebDAVServerConfig.serverID(fromMangaSourceID: oldSource.id),
                      let server = server(for: sid),
                      server.showInDiscover {
                reconstructed.append(MangaSourceConfig(
                    id: oldSource.id,
                    name: server.name,
                    kind: .webdav,
                    baseURL: server.displayAddressSummary,
                    isEnabled: oldSource.isEnabled
                ))
                handledIDs.insert(oldSource.id)
            }
        }

        for server in servers where server.showInDiscover {
            let sid = server.mangaSourceID
            guard !handledIDs.contains(sid) else { continue }
            let enabled = existingMap[sid]?.isEnabled ?? true
            reconstructed.append(MangaSourceConfig(
                id: sid,
                name: server.name,
                kind: .webdav,
                baseURL: server.displayAddressSummary,
                isEnabled: enabled
            ))
        }

        updatedSources = reconstructed
        if store.sources != updatedSources {
            store.sources = updatedSources
        }
        if store.selectedSourceID.isEmpty || !store.sources.contains(where: { $0.id == store.selectedSourceID && $0.isEnabled }) {
            store.selectedSourceID = store.enabledSources.first?.id ?? store.sources.first?.id ?? ""
        }
    }

    public func setUsingPublicAddress(_ isUsingPublic: Bool, for serverID: String) {
        Self.setStaticUsingPublicAddress(isUsingPublic, for: serverID)
        if isUsingPublic {
            activePublicServerIDs.insert(serverID)
        } else {
            activePublicServerIDs.remove(serverID)
        }
    }

    // MARK: - 后台线程安全读取接口

    public nonisolated static func snapshotConfig(for serverID: String) -> WebDAVServerConfig? {
        if let direct = WebDAVMirrorBox.shared.config(for: serverID) {
            return direct
        }
        let persisted = loadPersistedServers()
        WebDAVMirrorBox.shared.update(servers: persisted)
        return persisted.first(where: { $0.id == serverID })
    }

    public nonisolated static func isUsingPublicAddress(for serverID: String) -> Bool {
        WebDAVMirrorBox.shared.isUsingPublic(for: serverID)
    }

    public nonisolated static func setStaticUsingPublicAddress(_ isUsingPublic: Bool, for serverID: String) {
        WebDAVMirrorBox.shared.setUsingPublic(isUsingPublic, for: serverID)
    }

    private nonisolated static func updateMirror(servers: [WebDAVServerConfig]) {
        WebDAVMirrorBox.shared.update(servers: servers)
    }

    private nonisolated static func persistServers(_ list: [WebDAVServerConfig]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    private nonisolated static func loadPersistedServers() -> [WebDAVServerConfig] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let list = try? JSONDecoder().decode([WebDAVServerConfig].self, from: data) else {
            return []
        }
        return list
    }
}
