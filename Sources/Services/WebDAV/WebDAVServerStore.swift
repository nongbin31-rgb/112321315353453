import Foundation

/// WebDAV 服务器配置全局管理仓库（UI 响应式订阅 + 后台线程安全即时读取）
@MainActor
public final class WebDAVServerStore: ObservableObject {
    public static let shared = WebDAVServerStore()

    @Published public private(set) var servers: [WebDAVServerConfig] = []

    /// 记录各服务器当前是否处于「公网地址回退」状态（运行态提示）
    @Published public private(set) var activePublicServerIDs: Set<String> = []

    private static let storageKey = "keda_online_webdav_servers_v1"

    // 后台线程安全镜像（供 WebDAVClient / OnlineImageLoader 等 actor 零 MainActor 阻塞读取）
    private static let mirrorLock = NSLock()
    private static var mirroredServers: [String: WebDAVServerConfig] = [:]
    private static var usingPublicMap: [String: Bool] = [:]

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
        mirrorLock.lock()
        let direct = mirroredServers[serverID]
        mirrorLock.unlock()
        if let direct {
            return direct
        }
        let persisted = loadPersistedServers()
        updateMirror(servers: persisted)
        return persisted.first(where: { $0.id == serverID })
    }

    public nonisolated static func isUsingPublicAddress(for serverID: String) -> Bool {
        mirrorLock.lock()
        let val = usingPublicMap[serverID] ?? false
        mirrorLock.unlock()
        return val
    }

    public nonisolated static func setStaticUsingPublicAddress(_ isUsingPublic: Bool, for serverID: String) {
        mirrorLock.lock()
        usingPublicMap[serverID] = isUsingPublic
        mirrorLock.unlock()
    }

    private nonisolated static func updateMirror(servers: [WebDAVServerConfig]) {
        mirrorLock.lock()
        mirroredServers = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        mirrorLock.unlock()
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
