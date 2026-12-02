import CoreML
import CryptoKit
import Foundation

// MARK: - 已安装旗舰模型本地记录与线程安全快读快照

public struct InstalledFlagshipModelRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String { descriptor.id }
    public let descriptor: FlagshipUpscalerModelDescriptor
    /// 相对于模型仓库根目录的已编译 `.mlmodelc` 相对路径（如 `Models/span_illustration_v3_denoise.mlmodelc`）
    public let compiledRelativePath: String
    public let installedSizeBytes: Int64
    public let installedAt: Date

    public init(
        descriptor: FlagshipUpscalerModelDescriptor,
        compiledRelativePath: String,
        installedSizeBytes: Int64,
        installedAt: Date = Date()
    ) {
        self.descriptor = descriptor
        self.compiledRelativePath = compiledRelativePath
        self.installedSizeBytes = max(0, installedSizeBytes)
        self.installedAt = installedAt
    }
}

/// 线程安全只读快照（供 `ImageUpscalerConfig` 与后台推理引擎无锁/低开销读取，严格兼容 Swift 5.9 与 Swift 6）
public enum FlagshipUpscalerModelRegistrySnapshot {
    private static let lock = NSLock()
    private static var installedByID: [String: InstalledFlagshipModelRecord] = [:]
    private static var catalogByID: [String: FlagshipUpscalerModelDescriptor] = {
        var map: [String: FlagshipUpscalerModelDescriptor] = [:]
        for item in FlagshipUpscalerModelDescriptor.builtInCatalog {
            map[item.id] = item
        }
        return map
    }()
    private static var storageRootURL: URL = defaultRootDirectory()
    private static var hasBootstrapped = false

    private static func defaultRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FlagshipUpscalerModels", isDirectory: true)
    }

    private static func bootstrapIfNeededLocked() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        let registryURL = storageRootURL.appendingPathComponent("installed_registry.json")
        if let data = try? Data(contentsOf: registryURL),
           let records = try? JSONDecoder().decode([InstalledFlagshipModelRecord].self, from: data) {
            let fm = FileManager.default
            for rec in records {
                let fullURL = storageRootURL.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
                if fm.fileExists(atPath: fullURL.path) {
                    installedByID[rec.descriptor.id] = rec
                    catalogByID[rec.descriptor.id] = rec.descriptor
                }
            }
        }
    }

    static func update(
        rootURL: URL,
        installed: [String: InstalledFlagshipModelRecord],
        catalog: [FlagshipUpscalerModelDescriptor]
    ) {
        lock.lock()
        storageRootURL = rootURL
        hasBootstrapped = true
        installedByID = installed
        var merged: [String: FlagshipUpscalerModelDescriptor] = [:]
        for item in FlagshipUpscalerModelDescriptor.builtInCatalog {
            merged[item.id] = item
        }
        for item in catalog {
            merged[item.id] = item
        }
        for (_, rec) in installed {
            merged[rec.descriptor.id] = rec.descriptor
        }
        catalogByID = merged
        lock.unlock()
    }

    public static func descriptor(for id: String) -> FlagshipUpscalerModelDescriptor? {
        lock.lock()
        defer { lock.unlock() }
        bootstrapIfNeededLocked()
        return installedByID[id]?.descriptor ?? catalogByID[id]
    }

    public static func installedRecord(for id: String) -> (record: InstalledFlagshipModelRecord, compiledURL: URL)? {
        lock.lock()
        defer { lock.unlock() }
        bootstrapIfNeededLocked()
        guard let rec = installedByID[id] else { return nil }
        let url = storageRootURL.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (rec, url)
    }

    public static func scaleFactor(for id: String) -> Int {
        descriptor(for: id)?.scale ?? 2
    }

    public static func shortDisplayName(for id: String) -> String {
        descriptor(for: id)?.shortName ?? id
    }
}

// MARK: - 下载状态与错误定义

public enum FlagshipModelDownloadState: Equatable, Sendable {
    case idle
    case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying
    case installing
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .failed:
            return false
        }
    }
}

public enum FlagshipModelStoreError: LocalizedError {
    case invalidURL(String)
    case httpStatus(Int)
    case checksumMismatch(expected: String, actual: String)
    case invalidArchive(String)
    case compileFailed(String)
    case unsupportedLocalFile(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(url):
            return "模型下载地址无效：\(url)"
        case let .httpStatus(code):
            if code == 404 {
                return "远端模型文件尚未发布 (HTTP 404)，请先等待云端模型工坊构建完成或检查下载源"
            }
            return "模型下载失败（HTTP \(code)）"
        case let .checksumMismatch(expected, actual):
            return "模型文件 SHA-256 校验失败（期望 \(expected.prefix(8))，实际 \(actual.prefix(8))）"
        case let .invalidArchive(msg):
            return "模型压缩包解析失败：\(msg)"
        case let .compileFailed(msg):
            return "CoreML 模型本地编译失败：\(msg)"
        case let .unsupportedLocalFile(name):
            return "不支持的文件格式（\(name)），请导入 .mlmodelc.zip / .mlpackage.zip / .mlpackage / .mlmodel"
        case .cancelled:
            return "已取消下载"
        }
    }
}

// MARK: - 带实时进度的后台下载委托

private final class FlagshipDownloadBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var tempDestinationURL: URL?

    func download(
        url: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                self.continuation = cont
                self.onProgress = onProgress
                let config = URLSessionConfiguration.default
                config.timeoutIntervalForRequest = 45
                config.timeoutIntervalForResource = 600
                config.waitsForConnectivity = true
                let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = sess
                var req = URLRequest(url: url)
                req.setValue("KedaOnlineReader/1.0", forHTTPHeaderField: "User-Agent")
                let dlTask = sess.downloadTask(with: req)
                self.task = dlTask
                lock.unlock()
                dlTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        let dlTask = task
        let sess = session
        lock.unlock()
        dlTask?.cancel()
        sess?.invalidateAndCancel()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        onProgress = nil
        let sess = session
        session = nil
        task = nil
        lock.unlock()
        sess?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let handler = onProgress
        lock.unlock()
        let ratio: Double
        if totalBytesExpectedToWrite > 0 {
            ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
        } else {
            ratio = 0.0
        }
        handler?(ratio, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(FlagshipModelStoreError.httpStatus(http.statusCode)))
            return
        }

        let fm = FileManager.default
        let stableTemp = fm.temporaryDirectory
            .appendingPathComponent("flagship_dl_\(UUID().uuidString).tmp")
        do {
            if fm.fileExists(atPath: stableTemp.path) {
                try fm.removeItem(at: stableTemp)
            }
            try fm.moveItem(at: location, to: stableTemp)
            lock.lock()
            tempDestinationURL = stableTemp
            lock.unlock()
            finish(with: .success(stableTemp))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(FlagshipModelStoreError.cancelled))
        } else {
            finish(with: .failure(error))
        }
    }
}

// MARK: - 按需下载与本地模型管理主仓库

@MainActor
public final class FlagshipUpscalerModelStore: ObservableObject {
    public static let shared = FlagshipUpscalerModelStore()

    private static let mirrorPrefixKey = "flagship_upscaler_github_mirror_prefix"
    private static let customManifestURLKey = "flagship_upscaler_custom_manifest_url"

    /// 可选预设镜像前缀（帮助国内网络顺畅拉取 GitHub Releases 权重）
    public static let presetMirrorPrefixes: [(title: String, prefix: String)] = [
        ("直连 GitHub（默认）", ""),
        ("GHProxy 镜像 (gh-proxy.com)", "https://gh-proxy.com/"),
        ("GHFast 镜像 (ghfast.top)", "https://ghfast.top/"),
    ]

    @Published public private(set) var catalog: [FlagshipUpscalerModelDescriptor] = FlagshipUpscalerModelDescriptor.builtInCatalog
    @Published public private(set) var installedModels: [String: InstalledFlagshipModelRecord] = [:]
    @Published public private(set) var downloadStates: [String: FlagshipModelDownloadState] = [:]
    @Published public private(set) var isRefreshingManifest: Bool = false
    @Published public private(set) var lastManifestUpdatedAt: String? = nil
    @Published public private(set) var manifestErrorMessage: String? = nil

    @Published public var githubMirrorPrefix: String {
        didSet {
            UserDefaults.standard.set(githubMirrorPrefix, forKey: Self.mirrorPrefixKey)
        }
    }

    @Published public var customManifestURL: String {
        didSet {
            UserDefaults.standard.set(customManifestURL, forKey: Self.customManifestURLKey)
        }
    }

    private let rootDirectory: URL
    private let modelsDirectory: URL
    private let installedRegistryURL: URL
    private let cachedManifestURL: URL
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    private var activeDownloadBridges: [String: FlagshipDownloadBridge] = [:]

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.rootDirectory = base.appendingPathComponent("FlagshipUpscalerModels", isDirectory: true)
        self.modelsDirectory = rootDirectory.appendingPathComponent("Models", isDirectory: true)
        self.installedRegistryURL = rootDirectory.appendingPathComponent("installed_registry.json")
        self.cachedManifestURL = rootDirectory.appendingPathComponent("remote_manifest_cache.json")

        self.githubMirrorPrefix = UserDefaults.standard.string(forKey: Self.mirrorPrefixKey) ?? ""
        self.customManifestURL = UserDefaults.standard.string(forKey: Self.customManifestURLKey) ?? ""

        ensureDirectoriesExist()
        loadPersistedState()
        syncSnapshot()
    }

    // MARK: - 状态查询

    public func isInstalled(_ modelID: String) -> Bool {
        guard let rec = installedModels[modelID] else { return false }
        let full = rootDirectory.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
        return FileManager.default.fileExists(atPath: full.path)
    }

    public var installedOrderedList: [InstalledFlagshipModelRecord] {
        var result: [InstalledFlagshipModelRecord] = []
        let catalogOrder = catalog.map(\.id)
        for id in catalogOrder {
            if let rec = installedModels[id], isInstalled(id) {
                result.append(rec)
            }
        }
        let remaining = installedModels.values
            .filter { !catalogOrder.contains($0.descriptor.id) && isInstalled($0.descriptor.id) }
            .sorted { $0.installedAt > $1.installedAt }
        result.append(contentsOf: remaining)
        return result
    }

    public var totalInstalledBytes: Int64 {
        installedOrderedList.reduce(0) { $0 + $1.installedSizeBytes }
    }

    public var formattedTotalInstalledSize: String {
        let bytes = totalInstalledBytes
        if bytes <= 0 { return "0 MB" }
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    public func state(for modelID: String) -> FlagshipModelDownloadState {
        downloadStates[modelID] ?? .idle
    }

    public func descriptor(for modelID: String) -> FlagshipUpscalerModelDescriptor? {
        if let rec = installedModels[modelID] {
            return rec.descriptor
        }
        return catalog.first(where: { $0.id == modelID })
            ?? FlagshipUpscalerModelDescriptor.builtInCatalog.first(where: { $0.id == modelID })
    }

    public func resolvedDownloadURL(for rawURLString: String) -> URL? {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prefix = githubMirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty,
           (trimmed.hasPrefix("https://github.com/") || trimmed.hasPrefix("https://raw.githubusercontent.com/")) {
            let normalizedPrefix = prefix.hasSuffix("/") ? prefix : "\(prefix)/"
            return URL(string: normalizedPrefix + trimmed)
        }
        return URL(string: trimmed)
    }

    // MARK: - 远端清单同步

    public func refreshManifest() async {
        guard !isRefreshingManifest else { return }
        isRefreshingManifest = true
        manifestErrorMessage = nil
        defer { isRefreshingManifest = false }

        let rawManifestURL = customManifestURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? FlagshipUpscalerModelDescriptor.defaultManifestURLString
            : customManifestURL.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = resolvedDownloadURL(for: rawManifestURL) else {
            manifestErrorMessage = "清单地址格式无效"
            return
        }

        do {
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 25
            req.setValue("KedaOnlineReader/1.0", forHTTPHeaderField: "User-Agent")

            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw FlagshipModelStoreError.httpStatus(http.statusCode)
            }

            let decoded = try JSONDecoder().decode(FlagshipUpscalerManifest.self, from: data)
            guard !decoded.models.isEmpty else {
                manifestErrorMessage = "远端清单中暂无可用模型"
                return
            }

            try? data.write(to: cachedManifestURL, options: .atomic)
            applyMergedCatalog(remoteModels: decoded.models)
            lastManifestUpdatedAt = decoded.generatedAt
            syncSnapshot()
        } catch {
            manifestErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 按需下载与安装

    public func startDownload(for descriptor: FlagshipUpscalerModelDescriptor) {
        let modelID = descriptor.id
        if state(for: modelID).isBusy { return }

        guard let downloadURL = resolvedDownloadURL(for: descriptor.downloadURL) else {
            downloadStates[modelID] = .failed(FlagshipModelStoreError.invalidURL(descriptor.downloadURL).localizedDescription)
            return
        }

        let bridge = FlagshipDownloadBridge()
        activeDownloadBridges[modelID] = bridge
        downloadStates[modelID] = .downloading(progress: 0, receivedBytes: 0, totalBytes: descriptor.sizeBytes)

        let modelsDir = self.modelsDirectory
        let rootDir = self.rootDirectory

        let task = Task { [weak self] in
            do {
                let tempFileURL = try await bridge.download(url: downloadURL) { ratio, received, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading = self.downloadStates[modelID] {
                            self.downloadStates[modelID] = .downloading(
                                progress: ratio,
                                receivedBytes: received,
                                totalBytes: total > 0 ? total : descriptor.sizeBytes
                            )
                        }
                    }
                }

                defer {
                    try? FileManager.default.removeItem(at: tempFileURL)
                }

                try Task.checkCancellation()

                await MainActor.run {
                    self?.downloadStates[modelID] = .verifying
                }

                var effectiveDescriptor = descriptor
                let expectedHash = descriptor.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !expectedHash.isEmpty {
                    let actualHash = try await Task.detached(priority: .utility) {
                        try Self.computeSHA256(of: tempFileURL)
                    }.value
                    if actualHash != expectedHash {
                        // 云端可能刚刚重跑模型工坊更新了压缩包，静默刷新一次清单做二次核对
                        await self?.refreshManifest()
                        let refreshedDescriptor = await MainActor.run {
                            self?.descriptor(for: modelID)
                        }
                        let refreshedExpected = refreshedDescriptor?.sha256
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased() ?? ""
                        if !refreshedExpected.isEmpty, refreshedExpected == actualHash, let refreshedDescriptor {
                            effectiveDescriptor = refreshedDescriptor
                        } else {
                            throw FlagshipModelStoreError.checksumMismatch(
                                expected: refreshedExpected.isEmpty ? expectedHash : refreshedExpected,
                                actual: actualHash
                            )
                        }
                    }
                }

                try Task.checkCancellation()

                await MainActor.run {
                    self?.downloadStates[modelID] = .installing
                }

                let descriptorForInstall = effectiveDescriptor
                let installedRecord = try await Task.detached(priority: .utility) {
                    try Self.unpackAndInstallArchive(
                        archiveURL: tempFileURL,
                        descriptor: descriptorForInstall,
                        rootDirectory: rootDir,
                        modelsDirectory: modelsDir
                    )
                }.value

                await MainActor.run {
                    guard let self else { return }
                    self.activeDownloadTasks.removeValue(forKey: modelID)
                    self.activeDownloadBridges.removeValue(forKey: modelID)
                    self.installedModels[modelID] = installedRecord
                    self.downloadStates[modelID] = .idle
                    self.persistInstalledRegistry()
                    self.syncSnapshot()
                    UniversalCoreMLUpscalerService.shared.evictCachedModel(id: modelID)
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.cleanupActiveDownload(modelID: modelID, errorMessage: nil)
                }
            } catch FlagshipModelStoreError.cancelled {
                await MainActor.run {
                    self?.cleanupActiveDownload(modelID: modelID, errorMessage: nil)
                }
            } catch {
                await MainActor.run {
                    self?.cleanupActiveDownload(modelID: modelID, errorMessage: error.localizedDescription)
                }
            }
        }

        activeDownloadTasks[modelID] = task
    }

    public func cancelDownload(for modelID: String) {
        activeDownloadBridges[modelID]?.cancel()
        activeDownloadTasks[modelID]?.cancel()
        cleanupActiveDownload(modelID: modelID, errorMessage: nil)
    }

    private func cleanupActiveDownload(modelID: String, errorMessage: String?) {
        activeDownloadTasks.removeValue(forKey: modelID)
        activeDownloadBridges.removeValue(forKey: modelID)
        if let errorMessage, !errorMessage.isEmpty {
            downloadStates[modelID] = .failed(errorMessage)
        } else {
            downloadStates[modelID] = .idle
        }
    }

    // MARK: - 手动导入本地 CoreML 模型（.mlmodelc.zip / .mlpackage.zip / .mlpackage / .mlmodelc / .mlmodel）

    public func importLocalModel(from pickedURL: URL) async throws -> InstalledFlagshipModelRecord {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                pickedURL.stopAccessingSecurityScopedResource()
            }
        }

        let fm = FileManager.default
        let stagingCopy = fm.temporaryDirectory
            .appendingPathComponent("flagship_import_\(UUID().uuidString)_\(pickedURL.lastPathComponent)")
        if fm.fileExists(atPath: stagingCopy.path) {
            try? fm.removeItem(at: stagingCopy)
        }
        try fm.copyItem(at: pickedURL, to: stagingCopy)

        let rootDir = self.rootDirectory
        let modelsDir = self.modelsDirectory

        let record = try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: stagingCopy) }
            return try Self.processLocalImportFile(
                stagedURL: stagingCopy,
                originalFileName: pickedURL.lastPathComponent,
                rootDirectory: rootDir,
                modelsDirectory: modelsDir
            )
        }.value

        installedModels[record.descriptor.id] = record
        if !catalog.contains(where: { $0.id == record.descriptor.id }) {
            catalog.append(record.descriptor)
        }
        persistInstalledRegistry()
        syncSnapshot()
        UniversalCoreMLUpscalerService.shared.evictCachedModel(id: record.descriptor.id)
        return record
    }

    // MARK: - 删除与空间清理

    public func deleteInstalledModel(_ modelID: String) {
        cancelDownload(for: modelID)
        UniversalCoreMLUpscalerService.shared.evictCachedModel(id: modelID)

        if let rec = installedModels.removeValue(forKey: modelID) {
            let fullURL = rootDirectory.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
            try? FileManager.default.removeItem(at: fullURL)
            if rec.descriptor.isCustomImported {
                catalog.removeAll { $0.id == modelID }
            }
        }
        downloadStates[modelID] = .idle
        persistInstalledRegistry()
        syncSnapshot()
    }

    public func deleteAllInstalledModels() {
        for id in Array(activeDownloadTasks.keys) {
            cancelDownload(for: id)
        }
        UniversalCoreMLUpscalerService.shared.clearModelCache()
        for (_, rec) in installedModels {
            let fullURL = rootDirectory.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
            try? FileManager.default.removeItem(at: fullURL)
        }
        installedModels.removeAll()
        catalog.removeAll { $0.isCustomImported }
        downloadStates.removeAll()
        persistInstalledRegistry()
        syncSnapshot()
    }

    // MARK: - 持久化与内部文件工具

    private func ensureDirectoriesExist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableRoot = rootDirectory
        try? mutableRoot.setResourceValues(resourceValues)
    }

    private func loadPersistedState() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: cachedManifestURL),
           let manifest = try? JSONDecoder().decode(FlagshipUpscalerManifest.self, from: data),
           !manifest.models.isEmpty {
            applyMergedCatalog(remoteModels: manifest.models)
            lastManifestUpdatedAt = manifest.generatedAt
        }

        if let data = try? Data(contentsOf: installedRegistryURL),
           let records = try? JSONDecoder().decode([InstalledFlagshipModelRecord].self, from: data) {
            var validMap: [String: InstalledFlagshipModelRecord] = [:]
            for rec in records {
                let fullURL = rootDirectory.appendingPathComponent(rec.compiledRelativePath, isDirectory: true)
                if fm.fileExists(atPath: fullURL.path) {
                    validMap[rec.descriptor.id] = rec
                    if rec.descriptor.isCustomImported && !catalog.contains(where: { $0.id == rec.descriptor.id }) {
                        catalog.append(rec.descriptor)
                    }
                }
            }
            installedModels = validMap
        }
    }

    private func applyMergedCatalog(remoteModels: [FlagshipUpscalerModelDescriptor]) {
        var merged = remoteModels
        let remoteIDs = Set(remoteModels.map(\.id))
        for builtIn in FlagshipUpscalerModelDescriptor.builtInCatalog where !remoteIDs.contains(builtIn.id) {
            merged.append(builtIn)
        }
        for (_, rec) in installedModels where rec.descriptor.isCustomImported && !merged.contains(where: { $0.id == rec.descriptor.id }) {
            merged.append(rec.descriptor)
        }
        catalog = merged
    }

    private func persistInstalledRegistry() {
        let list = Array(installedModels.values)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: installedRegistryURL, options: .atomic)
        }
    }

    private func syncSnapshot() {
        FlagshipUpscalerModelRegistrySnapshot.update(
            rootURL: rootDirectory,
            installed: installedModels,
            catalog: catalog
        )
    }

    // MARK: - 离线文件处理（后台线程）

    private nonisolated static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data
            if #available(iOS 13.4, *) {
                chunk = (try handle.read(upToCount: 512 * 1024)) ?? Data()
            } else {
                chunk = handle.readData(ofLength: 512 * 1024)
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func directoryDiskSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private nonisolated static func unpackZipSafely(zipURL: URL, to destinationDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let entries = try LocalZipArchiveReader.listAllEntries(at: zipURL)
        guard !entries.isEmpty else {
            throw FlagshipModelStoreError.invalidArchive("压缩包为空")
        }

        // 统一解析符号链接（避免 iOS 下 /var 与 /private/var 前缀不一致导致误跳过所有条目）
        let baseDir = destinationDir.resolvingSymlinksInPath().standardizedFileURL
        var extractedCount = 0

        for entry in entries {
            let normalized = entry.path.replacingOccurrences(of: "\\", with: "/")
            let rawComponents = normalized.split(separator: "/").map(String.init)
            guard !rawComponents.isEmpty else { continue }
            // 严格防路径穿越并忽略 macOS 元数据目录
            if rawComponents.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "__MACOSX" }) {
                continue
            }
            if let last = rawComponents.last, last.hasPrefix("._") {
                continue
            }

            let targetURL = rawComponents.reduce(baseDir) { partial, segment in
                partial.appendingPathComponent(segment)
            }
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try LocalZipArchiveReader.extractEntry(at: zipURL, entry: entry, to: targetURL)
            extractedCount += 1
        }

        guard extractedCount > 0 else {
            throw FlagshipModelStoreError.invalidArchive("压缩包内无有效模型文件")
        }
    }

    private nonisolated static func findModelBundle(in dir: URL, suffix: String) -> URL? {
        let fm = FileManager.default
        let resolvedDir = dir.resolvingSymlinksInPath().standardizedFileURL
        if resolvedDir.lastPathComponent.lowercased().hasSuffix(suffix) {
            return resolvedDir
        }
        // 优先检查直接子目录（标准 .mlmodelc.zip 顶层即目标模型目录）
        if let children = try? fm.contentsOfDirectory(
            at: resolvedDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            if let direct = children.first(where: { $0.lastPathComponent.lowercased().hasSuffix(suffix) }) {
                return direct
            }
        }
        guard let enumerator = fm.enumerator(
            at: resolvedDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent.lowercased().hasSuffix(suffix) {
                return url
            }
        }
        return nil
    }

    private nonisolated static func unpackAndInstallArchive(
        archiveURL: URL,
        descriptor: FlagshipUpscalerModelDescriptor,
        rootDirectory: URL,
        modelsDirectory: URL
    ) throws -> InstalledFlagshipModelRecord {
        let fm = FileManager.default
        let extractDir = fm.temporaryDirectory.appendingPathComponent("flagship_extract_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: extractDir) }

        try unpackZipSafely(zipURL: archiveURL, to: extractDir)

        let compiledSourceURL: URL
        var tempCompiledToCleanup: URL? = nil
        defer {
            if let tempCompiledToCleanup {
                try? fm.removeItem(at: tempCompiledToCleanup)
            }
        }

        if let foundCompiled = findModelBundle(in: extractDir, suffix: ".mlmodelc") {
            compiledSourceURL = foundCompiled
        } else if let foundPackage = findModelBundle(in: extractDir, suffix: ".mlpackage") {
            do {
                let compiled = try MLModel.compileModel(at: foundPackage)
                compiledSourceURL = compiled
                tempCompiledToCleanup = compiled
            } catch {
                throw FlagshipModelStoreError.compileFailed(error.localizedDescription)
            }
        } else {
            throw FlagshipModelStoreError.invalidArchive("压缩包内未找到 .mlmodelc 或 .mlpackage 模型目录")
        }

        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let finalRelative = "Models/\(descriptor.id).mlmodelc"
        let finalURL = rootDirectory.appendingPathComponent(finalRelative, isDirectory: true)
        if fm.fileExists(atPath: finalURL.path) {
            try fm.removeItem(at: finalURL)
        }
        try fm.copyItem(at: compiledSourceURL, to: finalURL)

        let diskBytes = directoryDiskSize(at: finalURL)
        return InstalledFlagshipModelRecord(
            descriptor: descriptor,
            compiledRelativePath: finalRelative,
            installedSizeBytes: diskBytes,
            installedAt: Date()
        )
    }

    private nonisolated static func processLocalImportFile(
        stagedURL: URL,
        originalFileName: String,
        rootDirectory: URL,
        modelsDirectory: URL
    ) throws -> InstalledFlagshipModelRecord {
        let fm = FileManager.default
        let lower = originalFileName.lowercased()
        let extractDir = fm.temporaryDirectory.appendingPathComponent("flagship_local_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: extractDir) }

        let compiledSourceURL: URL
        var tempCompiledToCleanup: URL? = nil
        defer {
            if let tempCompiledToCleanup {
                try? fm.removeItem(at: tempCompiledToCleanup)
            }
        }

        if lower.hasSuffix(".zip") {
            try unpackZipSafely(zipURL: stagedURL, to: extractDir)
            if let foundCompiled = findModelBundle(in: extractDir, suffix: ".mlmodelc") {
                compiledSourceURL = foundCompiled
            } else if let foundPackage = findModelBundle(in: extractDir, suffix: ".mlpackage") {
                do {
                    let compiled = try MLModel.compileModel(at: foundPackage)
                    compiledSourceURL = compiled
                    tempCompiledToCleanup = compiled
                } catch {
                    throw FlagshipModelStoreError.compileFailed(error.localizedDescription)
                }
            } else {
                throw FlagshipModelStoreError.invalidArchive("ZIP 内未找到 .mlmodelc 或 .mlpackage")
            }
        } else if lower.hasSuffix(".mlmodelc") {
            compiledSourceURL = stagedURL
        } else if lower.hasSuffix(".mlpackage") || lower.hasSuffix(".mlmodel") {
            do {
                let compiled = try MLModel.compileModel(at: stagedURL)
                compiledSourceURL = compiled
                tempCompiledToCleanup = compiled
            } catch {
                throw FlagshipModelStoreError.compileFailed(error.localizedDescription)
            }
        } else {
            throw FlagshipModelStoreError.unsupportedLocalFile(originalFileName)
        }

        // 加载验证并自动探测输入输出名称、Tile 尺寸与放大倍率
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let probedModel = try MLModel(contentsOf: compiledSourceURL, configuration: config)
        let desc = probedModel.modelDescription

        var detectedInputName = "input"
        var detectedTileSize = 128
        for (name, feature) in desc.inputDescriptionsByName {
            if feature.type == .multiArray, let constraint = feature.multiArrayConstraint {
                detectedInputName = name
                let shape = constraint.shape.map(\.intValue)
                if shape.count == 4, shape[2] >= 32, shape[2] == shape[3] {
                    detectedTileSize = shape[2]
                }
                break
            }
        }

        var detectedOutputName = "output"
        var detectedScale = 2
        for (name, feature) in desc.outputDescriptionsByName {
            if feature.type == .multiArray {
                detectedOutputName = name
                if let constraint = feature.multiArrayConstraint {
                    let shape = constraint.shape.map(\.intValue)
                    if shape.count == 4, shape[2] >= detectedTileSize, shape[2] % detectedTileSize == 0 {
                        detectedScale = max(1, min(4, shape[2] / detectedTileSize))
                    }
                }
                break
            }
        }

        let baseName = originalFileName
            .replacingOccurrences(of: ".mlmodelc.zip", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".mlpackage.zip", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".mlmodelc", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".mlpackage", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".mlmodel", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".zip", with: "", options: .caseInsensitive)
        let sanitizedID = "custom_" + baseName
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9_\\-]", with: "_", options: .regularExpression)
            .prefix(40)
        let uniqueID = "\(sanitizedID)_\(String(UUID().uuidString.prefix(6)).lowercased())"

        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let finalRelative = "Models/\(uniqueID).mlmodelc"
        let finalURL = rootDirectory.appendingPathComponent(finalRelative, isDirectory: true)
        if fm.fileExists(atPath: finalURL.path) {
            try fm.removeItem(at: finalURL)
        }
        try fm.copyItem(at: compiledSourceURL, to: finalURL)

        let diskBytes = directoryDiskSize(at: finalURL)
        let descriptor = FlagshipUpscalerModelDescriptor(
            id: uniqueID,
            name: baseName.isEmpty ? "自定义 CoreML 模型" : baseName,
            shortName: baseName.isEmpty ? "自定义模型" : String(baseName.prefix(16)),
            architecture: "Custom CoreML",
            category: .custom,
            scale: detectedScale,
            tileSize: detectedTileSize,
            overlapMargin: detectedTileSize >= 128 ? 8 : 4,
            inputName: detectedInputName,
            outputName: detectedOutputName,
            packageFormat: "local",
            archiveFileName: originalFileName,
            downloadURL: "",
            sizeBytes: diskBytes,
            sha256: "",
            recommended: false,
            badge: "本地导入",
            summary: "由用户从本地文件导入（输入 \(detectedInputName) \(detectedTileSize)×\(detectedTileSize) → \(detectedScale)x）。",
            license: "Local Import",
            minIOSVersion: "15.0",
            isCustomImported: true
        )

        return InstalledFlagshipModelRecord(
            descriptor: descriptor,
            compiledRelativePath: finalRelative,
            installedSizeBytes: diskBytes,
            installedAt: Date()
        )
    }
}
