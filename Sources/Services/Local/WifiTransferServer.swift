import CoreImage
import Darwin
import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Data Models

public struct WifiTransferActiveItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileName: String
    public var receivedBytes: Int64
    public var totalBytes: Int64

    public var progress: Double {
        guard totalBytes > 0 else { return 1.0 }
        return min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
    }
}

public struct WifiTransferLogEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let isError: Bool
    public let timestamp: Date

    public init(title: String, detail: String, isError: Bool = false, timestamp: Date = Date()) {
        self.id = UUID().uuidString
        self.title = title
        self.detail = detail
        self.isError = isError
        self.timestamp = timestamp
    }
}

struct WifiBasicAuthSnapshot: Sendable {
    let enabled: Bool
    let username: String
    let password: String

    func verify(authorizationHeader: String?) -> Bool {
        guard enabled else { return true }
        guard let header = authorizationHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              header.lowercased().hasPrefix("basic ") else {
            return false
        }
        let b64 = String(header.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: b64),
              let decoded = String(data: data, encoding: .utf8) else {
            return false
        }
        return decoded == "\(username):\(password)"
    }
}

// MARK: - Network Interface IP Helper

enum WifiNetworkInterfaceHelper {
    /// 获取设备当前最佳局域网 IPv4 地址（优先 Wi-Fi `en0` 与热点 `bridge*`，排除蜂窝移动基带 `pdp_ip*`）
    static func currentLANIPv4Address() -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return nil
        }
        defer { freeifaddrs(firstAddr) }

        var candidates: [(score: Int, ip: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ifa = cursor?.pointee {
            defer { cursor = ifa.ifa_next }

            let flags = Int32(ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: ifa.ifa_name)
            // 排除蜂窝网络与 VPN 虚拟隧道接口
            if name.hasPrefix("pdp_ip") || name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("llw") || name.hasPrefix("awdl") {
                continue
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let res = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard res == 0 else { continue }
            let ip = String(cString: hostBuffer)
            guard !ip.isEmpty, !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") else { continue }

            let score: Int
            if name == "en0" {
                score = 100
            } else if name.hasPrefix("bridge") {
                score = 90
            } else if name.hasPrefix("en") && isPrivateIPv4(ip) {
                score = 80
            } else if isPrivateIPv4(ip) {
                score = 60
            } else {
                score = 20
            }
            candidates.append((score, ip))
        }

        candidates.sort { $0.score > $1.score }
        return candidates.first?.ip
    }

    private static func isPrivateIPv4(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") { return true }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }
}

// MARK: - MainActor Observable Manager

/// 局域网 WiFi 传书全局状态与服务生命周期管理器
@MainActor
public final class WifiTransferManager: ObservableObject {
    public static let shared = WifiTransferManager()

    private enum PrefKeys {
        static let preferredPort = "keda_online_wifi_preferred_port_v1"
        static let keepAwake = "keda_online_wifi_keep_awake_v1"
        static let dimScreen = "keda_online_wifi_dim_screen_v1"
        static let autoStart = "keda_online_wifi_auto_start_v1"
        static let authEnabled = "keda_online_wifi_auth_enabled_v1"
        static let authUsername = "keda_online_wifi_auth_username_v1"
        static let authPassword = "keda_online_wifi_auth_password_v1"
    }

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isStarting: Bool = false
    @Published public private(set) var ipAddress: String?
    @Published public private(set) var activePort: UInt16 = 8080
    @Published public private(set) var errorMessage: String?

    @Published public private(set) var activeTransfers: [WifiTransferActiveItem] = []
    @Published public private(set) var recentLogs: [WifiTransferLogEntry] = []

    @Published public var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: PrefKeys.keepAwake)
            syncPowerAndBrightnessPolicy()
        }
    }

    @Published public var dimScreenWhileRunning: Bool {
        didSet {
            UserDefaults.standard.set(dimScreenWhileRunning, forKey: PrefKeys.dimScreen)
            syncPowerAndBrightnessPolicy()
        }
    }

    @Published public var autoStartOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoStartOnLaunch, forKey: PrefKeys.autoStart)
        }
    }

    @Published public var authEnabled: Bool {
        didSet {
            UserDefaults.standard.set(authEnabled, forKey: PrefKeys.authEnabled)
            pushAuthConfigToEngine()
        }
    }

    @Published public var authUsername: String {
        didSet {
            UserDefaults.standard.set(authUsername, forKey: PrefKeys.authUsername)
            pushAuthConfigToEngine()
        }
    }

    @Published public var authPassword: String {
        didSet {
            UserDefaults.standard.set(authPassword, forKey: PrefKeys.authPassword)
            pushAuthConfigToEngine()
        }
    }

    public var serverURLString: String? {
        guard isRunning, let ip = ipAddress, !ip.isEmpty else { return nil }
        return "http://\(ip):\(activePort)"
    }

    private weak var boundStore: AppStore?
    private var engine: WifiHTTPServerEngine?
    private var savedBrightnessBeforeDim: CGFloat?
    private var hasAutoStartedOnce = false

    private init() {
        let ud = UserDefaults.standard
        if ud.object(forKey: PrefKeys.keepAwake) == nil {
            self.keepScreenAwake = true
        } else {
            self.keepScreenAwake = ud.bool(forKey: PrefKeys.keepAwake)
        }
        self.dimScreenWhileRunning = ud.bool(forKey: PrefKeys.dimScreen)
        self.autoStartOnLaunch = ud.bool(forKey: PrefKeys.autoStart)
        self.authEnabled = ud.bool(forKey: PrefKeys.authEnabled)

        let savedUser = ud.string(forKey: PrefKeys.authUsername)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authUsername = (savedUser?.isEmpty == false) ? savedUser! : "admin"

        let savedPass = ud.string(forKey: PrefKeys.authPassword)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authPassword = (savedPass?.isEmpty == false) ? savedPass! : "1234"

        let savedPort = ud.integer(forKey: PrefKeys.preferredPort)
        if savedPort >= 1024 && savedPort <= 65535 {
            self.activePort = UInt16(savedPort)
        }

        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.restoreScreenBrightnessIfNeeded()
            }
        }
        #endif
    }

    public func bind(store: AppStore) {
        self.boundStore = store
    }

    public func bindAndAutoStartIfNeeded(store: AppStore) {
        self.boundStore = store
        guard !hasAutoStartedOnce else { return }
        hasAutoStartedOnce = true
        if autoStartOnLaunch && !isRunning && !isStarting {
            start(store: store)
        }
    }

    public func refreshNetworkAddress() {
        self.ipAddress = WifiNetworkInterfaceHelper.currentLANIPv4Address()
    }

    public func start(store: AppStore? = nil) {
        if let store {
            self.boundStore = store
        }
        guard !isRunning && !isStarting else { return }

        refreshNetworkAddress()
        guard ipAddress != nil else {
            errorMessage = "未检测到局域网 Wi-Fi 或个人热点连接，请先连接同一局域网后重试。"
            return
        }

        errorMessage = nil
        isStarting = true

        let authSnap = currentAuthSnapshot()
        let newEngine = WifiHTTPServerEngine(authSnapshot: authSnap, delegate: self)
        self.engine = newEngine

        newEngine.start(preferredPort: 8080) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isStarting = false
                switch result {
                case .success(let boundPort):
                    self.activePort = boundPort
                    self.ipAddress = WifiNetworkInterfaceHelper.currentLANIPv4Address() ?? self.ipAddress
                    self.isRunning = true
                    self.errorMessage = nil
                    self.syncPowerAndBrightnessPolicy()
                case .failure(let err):
                    self.engine = nil
                    self.isRunning = false
                    self.errorMessage = "启动局域网传书服务失败：\(err.localizedDescription)"
                    self.restorePowerAndBrightnessAll()
                }
            }
        }
    }

    public func stop() {
        engine?.stop()
        engine = nil
        isRunning = false
        isStarting = false
        activeTransfers.removeAll()
        restorePowerAndBrightnessAll()
    }

    public func updateCredentials(username: String, password: String) {
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { self.authUsername = u }
        if !p.isEmpty { self.authPassword = p }
        pushAuthConfigToEngine()
    }

    public func restoreScreenBrightnessTemporarily() {
        restoreScreenBrightnessIfNeeded()
    }

    // MARK: - QR Code Generation

    #if canImport(UIKit)
    public static func generateQRCode(from text: String) -> UIImage? {
        guard !text.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let scale: CGFloat = 10.0
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
    #endif

    // MARK: - Power & Screen Brightness Management

    private func syncPowerAndBrightnessPolicy() {
        #if canImport(UIKit)
        if isRunning {
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
            if dimScreenWhileRunning {
                let current = UIScreen.main.brightness
                if savedBrightnessBeforeDim == nil && current > 0.06 {
                    savedBrightnessBeforeDim = current
                }
                if current > 0.05 {
                    UIScreen.main.brightness = 0.03
                }
            } else {
                restoreScreenBrightnessIfNeeded()
            }
        } else {
            restorePowerAndBrightnessAll()
        }
        #endif
    }

    private func restoreScreenBrightnessIfNeeded() {
        #if canImport(UIKit)
        if let saved = savedBrightnessBeforeDim {
            UIScreen.main.brightness = saved
            savedBrightnessBeforeDim = nil
        }
        #endif
    }

    private func restorePowerAndBrightnessAll() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = false
        restoreScreenBrightnessIfNeeded()
        #endif
    }

    private func currentAuthSnapshot() -> WifiBasicAuthSnapshot {
        WifiBasicAuthSnapshot(
            enabled: authEnabled,
            username: authUsername,
            password: authPassword
        )
    }

    private func pushAuthConfigToEngine() {
        engine?.updateAuthSnapshot(currentAuthSnapshot())
    }

    // MARK: - Callbacks from HTTP Server Engine

    fileprivate func updateChunkProgress(id: String, fileName: String, received: Int64, total: Int64) {
        if let idx = activeTransfers.firstIndex(where: { $0.id == id }) {
            activeTransfers[idx].receivedBytes = received
            activeTransfers[idx].totalBytes = max(total, received)
        } else {
            activeTransfers.append(
                WifiTransferActiveItem(
                    id: id,
                    fileName: fileName,
                    receivedBytes: received,
                    totalBytes: max(total, received)
                )
            )
        }
    }

    fileprivate func clearBatchTransfers(batchPrefix: String) {
        activeTransfers.removeAll { $0.id.hasPrefix(batchPrefix) }
    }

    fileprivate func appendLog(_ entry: WifiTransferLogEntry) {
        recentLogs.insert(entry, at: 0)
        if recentLogs.count > 30 {
            recentLogs.removeLast(recentLogs.count - 30)
        }
    }

    // MARK: - API Business Actions (Executed on MainActor)

    fileprivate func buildLibraryJSONData() -> Data {
        let library = LocalMangaLibraryManager.shared
        let records = library.records
        let totalSize = library.totalDiskSizeBytes()

        let recordDicts: [[String: Any]] = records.map { rec in
            let vols = rec.resolvedVolumes
            let volDicts: [[String: Any]] = vols.enumerated().map { vIdx, vol in
                [
                    "id": vol.id,
                    "title": vol.title,
                    "shortLabel": LocalVolumeNaming.shortDisplayLabel(for: vol, index: vIdx),
                    "format": vol.format.displayTag,
                    "fileSizeBytes": vol.fileSizeBytes,
                    "pageCount": vol.pageCount,
                ]
            }
            return [
                "id": rec.id,
                "title": rec.title,
                "author": rec.author ?? "",
                "format": rec.format.displayTag,
                "fileSizeBytes": rec.fileSizeBytes,
                "pageCount": rec.pageCount,
                "chapterCount": rec.chapterCount,
                "volumeCount": rec.volumeCount,
                "coverVolumeId": rec.resolvedCoverVolumeID,
                "importedAt": Int64(rec.importedAt.timeIntervalSince1970 * 1000),
                "volumes": volDicts,
            ]
        }

        let payload: [String: Any] = [
            "appName": "FirstLove",
            "totalCount": records.count,
            "totalSizeBytes": totalSize,
            "records": recordDicts,
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data("{}".utf8)
    }

    fileprivate func finalizeUploadedBatch(
        batchId: String,
        batchDir: URL,
        targetRecordId: String?,
        mergeAsCollection: Bool,
        collectionTitle: String?
    ) async -> (ok: Bool, statusCode: Int, responseData: Data) {
        defer {
            clearBatchTransfers(batchPrefix: "\(batchId)::")
            try? FileManager.default.removeItem(at: batchDir)
        }

        guard let store = boundStore else {
            return makeJSONResult(ok: false, status: 500, message: "应用书库尚未就绪，请先打开 FirstLove 主界面")
        }

        // 第 1 阶段：在后台线程扫描暂存目录并将散装图片文件夹无损打包为 .cbz
        let prepared = await Task.detached(priority: .userInitiated) {
            Self.prepareImportableArchivesSync(
                in: batchDir,
                mergeAsCollection: mergeAsCollection,
                customCollectionTitle: collectionTitle
            )
        }.value

        guard !prepared.archiveURLs.isEmpty else {
            let reason = prepared.packErrors.first ?? "未检测到有效的 CBZ / ZIP / PDF / EPUB 漫画或图片文件"
            appendLog(WifiTransferLogEntry(title: "导入未成功", detail: reason, isError: true))
            return makeJSONResult(ok: false, status: 400, message: reason)
        }

        // 第 2 阶段：追加分册或导入新漫画（含多卷合集自动合并）
        if let targetID = targetRecordId, !targetID.isEmpty {
            let outcome = await store.appendFilesToLocalCollection(
                recordID: targetID,
                urls: prepared.archiveURLs
            )
            LocalMangaLibraryManager.shared.sortCollectionVolumesNaturally(recordID: targetID)
            _ = store.refreshLocalCollectionState(recordID: targetID)

            let targetTitle = LocalMangaLibraryManager.shared.record(for: targetID)?.title ?? "漫画合集"
            let allFailed = prepared.packErrors + outcome.failedNames
            if outcome.addedCount > 0 {
                let msg = allFailed.isEmpty
                    ? "已向《\(targetTitle)》追加 \(outcome.addedCount) 册分卷"
                    : "已追加 \(outcome.addedCount) 册，失败 \(allFailed.count) 项"
                appendLog(WifiTransferLogEntry(title: targetTitle, detail: "追加 \(outcome.addedCount) 册分卷"))
                return makeJSONResult(ok: true, status: 200, message: msg, extra: ["importedCount": outcome.addedCount])
            } else {
                let errText = allFailed.joined(separator: "；")
                appendLog(WifiTransferLogEntry(title: "追加分册失败", detail: errText, isError: true))
                return makeJSONResult(ok: false, status: 400, message: errText.isEmpty ? "追加分册失败" : errText)
            }
        } else {
            let outcome = await store.importLocalMangaFiles(urls: prepared.archiveURLs)
            let allFailed = prepared.packErrors + outcome.failedNames

            guard !outcome.imported.isEmpty else {
                let errText = allFailed.joined(separator: "；")
                appendLog(WifiTransferLogEntry(title: "上传导入失败", detail: errText, isError: true))
                return makeJSONResult(ok: false, status: 400, message: errText.isEmpty ? "导入失败" : errText)
            }

            // 判断是否应聚合成单部多册合集（用户勾选合并，或整个上传来自同一个多卷文件夹）
            let shouldMerge = (mergeAsCollection || prepared.sharedSingleTopFolderName != nil) && outcome.imported.count >= 2
            if shouldMerge {
                let importedIDs = outcome.imported.map(\.id)
                let primaryID = importedIDs[0]
                let restIDs = Array(importedIDs.dropFirst())
                _ = store.mergeLocalRecordsIntoCollection(targetID: primaryID, sourceIDs: restIDs)
                LocalMangaLibraryManager.shared.sortCollectionVolumesNaturally(recordID: primaryID)

                let preferredTitle = [collectionTitle, prepared.sharedSingleTopFolderName]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                if let preferredTitle {
                    _ = store.renameLocalMangaCollection(recordID: primaryID, newTitle: preferredTitle)
                } else {
                    _ = store.refreshLocalCollectionState(recordID: primaryID)
                }

                let finalTitle = LocalMangaLibraryManager.shared.record(for: primaryID)?.title ?? "多册合集"
                let msg = "已合并入库《\(finalTitle)》（共 \(outcome.imported.count) 册）"
                appendLog(WifiTransferLogEntry(title: finalTitle, detail: "合集入库 · 共 \(outcome.imported.count) 册"))
                return makeJSONResult(ok: true, status: 200, message: msg, extra: ["importedCount": outcome.imported.count])
            } else {
                if outcome.imported.count == 1,
                   let custom = collectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !custom.isEmpty {
                    _ = store.renameLocalMangaCollection(recordID: outcome.imported[0].id, newTitle: custom)
                }

                if outcome.imported.count == 1 {
                    let rec = LocalMangaLibraryManager.shared.record(for: outcome.imported[0].id)
                    let name = rec?.title ?? outcome.imported[0].title
                    let pages = rec?.pageCount ?? 0
                    appendLog(WifiTransferLogEntry(title: name, detail: "已加入书架 · \(pages) 页"))
                } else {
                    appendLog(WifiTransferLogEntry(title: "批量导入 \(outcome.imported.count) 部漫画", detail: "已全部同步至书架"))
                }

                let msg = allFailed.isEmpty
                    ? "成功导入 \(outcome.imported.count) 部漫画并加入书架"
                    : "成功导入 \(outcome.imported.count) 部，失败 \(allFailed.count) 项"
                return makeJSONResult(ok: true, status: 200, message: msg, extra: ["importedCount": outcome.imported.count])
            }
        }
    }

    fileprivate func handleRename(recordId: String, newTitle: String) -> (ok: Bool, statusCode: Int, responseData: Data) {
        guard let store = boundStore else {
            return makeJSONResult(ok: false, status: 500, message: "书库未绑定")
        }
        let ok = store.renameLocalMangaCollection(recordID: recordId, newTitle: newTitle)
        return makeJSONResult(ok: ok, status: ok ? 200 : 400, message: ok ? "已重命名" : "重命名失败")
    }

    fileprivate func handleSetCover(recordId: String, volumeId: String) -> (ok: Bool, statusCode: Int, responseData: Data) {
        guard let store = boundStore else {
            return makeJSONResult(ok: false, status: 500, message: "书库未绑定")
        }
        LocalMangaLibraryManager.shared.setCollectionCover(recordID: recordId, volumeID: volumeId)
        _ = store.refreshLocalCollectionState(recordID: recordId)
        return makeJSONResult(ok: true, status: 200, message: "已更新封面")
    }

    fileprivate func handleDelete(recordId: String, volumeId: String?) -> (ok: Bool, statusCode: Int, responseData: Data) {
        guard let store = boundStore else {
            return makeJSONResult(ok: false, status: 500, message: "书库未绑定")
        }
        let ok: Bool
        if let volumeId, !volumeId.isEmpty {
            ok = store.deleteLocalMangaVolumeCompletely(recordID: recordId, volumeID: volumeId)
        } else {
            ok = store.deleteLocalMangaCollectionCompletely(recordID: recordId)
        }
        return makeJSONResult(ok: ok, status: ok ? 200 : 404, message: ok ? "已删除" : "未找到目标漫画")
    }

    /// 解析导出下载目标（单册直出物理文件；多册合集自动无损打包为临时 .zip）
    fileprivate func prepareDownloadTarget(
        recordId: String,
        volumeId: String?
    ) async -> (fileURL: URL, downloadFileName: String, deleteAfterSend: Bool)? {
        let library = LocalMangaLibraryManager.shared
        guard let record = library.record(for: recordId) else { return nil }
        let vols = record.resolvedVolumes
        guard !vols.isEmpty else { return nil }

        if let volumeId, !volumeId.isEmpty {
            guard let vol = vols.first(where: { $0.id == volumeId }),
                  let url = library.resolvedArchiveFileURL(for: vol.archiveFileName) else {
                return nil
            }
            let safeTitle = Self.sanitizeDownloadName(vol.title)
            return (url, "\(safeTitle).\(vol.format.rawValue)", false)
        }

        if vols.count == 1 {
            let vol = vols[0]
            guard let url = library.resolvedArchiveFileURL(for: vol.archiveFileName) else { return nil }
            let safeTitle = Self.sanitizeDownloadName(record.title)
            return (url, "\(safeTitle).\(vol.format.rawValue)", false)
        }

        // 多册合集整本导出：在后台线程将所有分册无损打包为单个 .zip
        let safeSeriesTitle = Self.sanitizeDownloadName(record.title)
        let entries: [(fileURL: URL, archiveFileName: String)] = vols.enumerated().compactMap { idx, vol in
            guard let url = library.resolvedArchiveFileURL(for: vol.archiveFileName) else { return nil }
            let label = LocalVolumeNaming.shortDisplayLabel(for: vol, index: idx)
            let itemName = Self.sanitizeDownloadName("\(record.title) - \(label)") + ".\(vol.format.rawValue)"
            return (url, itemName)
        }
        guard !entries.isEmpty else { return nil }

        let tempZipURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fl_export_\(UUID().uuidString.lowercased()).zip")

        let packedOK = await Task.detached(priority: .userInitiated) {
            do {
                try LocalCBZPacker.packFilesToZip(entries: entries, outputURL: tempZipURL)
                return true
            } catch {
                return false
            }
        }.value

        guard packedOK else { return nil }
        return (tempZipURL, "\(safeSeriesTitle)（合集共\(entries.count)册）.zip", true)
    }

    // MARK: - Batch Directory Scanner & Image-to-CBZ Packer

    private nonisolated static func prepareImportableArchivesSync(
        in batchDir: URL,
        mergeAsCollection: Bool,
        customCollectionTitle: String?
    ) -> (archiveURLs: [URL], sharedSingleTopFolderName: String?, packErrors: [String]) {
        let fm = FileManager.default
        let packedOutDir = batchDir.appendingPathComponent("_packed_cbz_", isDirectory: true)
        try? fm.createDirectory(at: packedOutDir, withIntermediateDirectories: true)

        guard let topItems = try? fm.contentsOfDirectory(
            at: batchDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], nil, [])
        }

        let userItems = topItems.filter { $0.lastPathComponent != "_packed_cbz_" }
        var topDirectories: [URL] = []
        var rootArchives: [URL] = []
        var rootLooseImages: [URL] = []

        for item in userItems {
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if vals?.isDirectory == true {
                topDirectories.append(item)
            } else if vals?.isRegularFile == true {
                if isArchiveFile(item) {
                    rootArchives.append(item)
                } else if LocalCBZPacker.supportedImageExtensions.contains(item.pathExtension.lowercased()) {
                    rootLooseImages.append(item)
                }
            }
        }

        var collectedArchives: [URL] = rootArchives
        var packErrors: [String] = []

        // 情况 1：用户直接多选了一组散装图片（无文件夹包裹） -> 打包为单部 CBZ
        if !rootLooseImages.isEmpty {
            let stageDir = packedOutDir.appendingPathComponent("loose_stage", isDirectory: true)
            try? fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            for img in rootLooseImages {
                let dst = stageDir.appendingPathComponent(img.lastPathComponent)
                try? fm.moveItem(at: img, to: dst)
            }
            let baseName = sanitizeDownloadName(
                (customCollectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? customCollectionTitle!
                    : "导入图片漫画"
            )
            let outCBZ = packedOutDir.appendingPathComponent("\(baseName).cbz")
            do {
                try LocalCBZPacker.packImageDirectoryToCBZ(sourceDirectory: stageDir, outputURL: outCBZ)
                collectedArchives.append(outCBZ)
            } catch {
                packErrors.append("\(baseName)（\(error.localizedDescription)）")
            }
        }

        // 情况 2：处理上传的各个顶层文件夹（可能含多卷归档、单部散图、或多卷散图子目录）
        for topDir in topDirectories {
            let folderName = topDir.lastPathComponent
            let nestedArchives = findAllArchivesRecursively(in: topDir)
            if !nestedArchives.isEmpty {
                collectedArchives.append(contentsOf: nestedArchives)
            }

            // 检查是否同时或单独包含散装图片
            if LocalCBZPacker.containsSupportedImages(in: topDir) {
                // 若顶层文件夹内无直接图片，而是多个纯图片子目录且开启了合集合并 -> 每个子目录封为一卷 CBZ
                let subSplitCandidates = splitVolumeImageSubdirectoriesIfApplicable(in: topDir, forceVolumeSplit: mergeAsCollection && nestedArchives.isEmpty)
                if let volumeDirs = subSplitCandidates, volumeDirs.count >= 2 {
                    for vDir in volumeDirs {
                        let volName = sanitizeDownloadName(vDir.lastPathComponent)
                        let outCBZ = uniqueFileURL(in: packedOutDir, baseName: volName, ext: "cbz")
                        do {
                            try LocalCBZPacker.packImageDirectoryToCBZ(sourceDirectory: vDir, outputURL: outCBZ)
                            collectedArchives.append(outCBZ)
                        } catch {
                            packErrors.append("\(volName)（\(error.localizedDescription)）")
                        }
                    }
                } else {
                    let safeFolder = sanitizeDownloadName(folderName)
                    let outCBZ = uniqueFileURL(in: packedOutDir, baseName: safeFolder, ext: "cbz")
                    do {
                        try LocalCBZPacker.packImageDirectoryToCBZ(sourceDirectory: topDir, outputURL: outCBZ)
                        collectedArchives.append(outCBZ)
                    } catch {
                        packErrors.append("\(safeFolder)（\(error.localizedDescription)）")
                    }
                }
            }
        }

        collectedArchives.sort {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        // 若整个批次只拖入了唯一一个顶层文件夹（例如《孤高之人》内含 17 个 .zip），自动提取该文件夹名将它们聚合成合集
        let sharedSingleTopFolder: String? = (rootArchives.isEmpty && rootLooseImages.isEmpty && topDirectories.count == 1)
            ? topDirectories[0].lastPathComponent
            : nil

        return (collectedArchives, sharedSingleTopFolder, packErrors)
    }

    private nonisolated static func isArchiveFile(_ url: URL) -> Bool {
        if LocalMangaFormat.detect(from: url) != nil {
            return true
        }
        return LocalMangaFormat.detectWithMagicFallback(from: url) != nil
    }

    private nonisolated static func findAllArchivesRecursively(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var found: [URL] = []
        for case let fileURL as URL in enumerator {
            let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if vals?.isRegularFile == true, isArchiveFile(fileURL) {
                found.append(fileURL)
            }
        }
        return found
    }

    private nonisolated static func splitVolumeImageSubdirectoriesIfApplicable(
        in topDir: URL,
        forceVolumeSplit: Bool
    ) -> [URL]? {
        guard forceVolumeSplit,
              let children = try? FileManager.default.contentsOfDirectory(
                  at: topDir,
                  includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        var subDirs: [URL] = []
        for child in children {
            let vals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if vals?.isRegularFile == true && LocalCBZPacker.supportedImageExtensions.contains(child.pathExtension.lowercased()) {
                // 顶层直接有图片，说明整个文件夹本身就是单卷漫画，不拆分
                return nil
            }
            if vals?.isDirectory == true && LocalCBZPacker.containsSupportedImages(in: child) {
                subDirs.append(child)
            }
        }
        guard subDirs.count >= 2 else { return nil }
        subDirs.sort {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return subDirs
    }

    private nonisolated static func uniqueFileURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName)_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    private nonisolated static func sanitizeDownloadName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Manga" : cleaned
    }

    private nonisolated func makeJSONResult(
        ok: Bool,
        status: Int,
        message: String,
        extra: [String: Any] = [:]
    ) -> (ok: Bool, statusCode: Int, responseData: Data) {
        var dict: [String: Any] = [
            "ok": ok,
            "message": message,
        ]
        for (k, v) in extra {
            dict[k] = v
        }
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [])) ?? Data("{}".utf8)
        return (ok, status, data)
    }
}

// MARK: - Network.framework HTTP/1.1 Server Engine

private final class WifiHTTPServerEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.firstlove.wifi.httpserver", qos: .userInitiated)
    private let authLock = NSLock()
    private var authSnapshot: WifiBasicAuthSnapshot
    private weak var delegate: WifiTransferManager?

    private var listener: NWListener?
    private var openConnections: [UUID: WifiHTTPConnectionSession] = [:]
    private let batchesRootDirectory: URL

    init(authSnapshot: WifiBasicAuthSnapshot, delegate: WifiTransferManager) {
        self.authSnapshot = authSnapshot
        self.delegate = delegate
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("FirstLoveWifiBatches", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.batchesRootDirectory = root
    }

    func updateAuthSnapshot(_ snapshot: WifiBasicAuthSnapshot) {
        authLock.lock()
        self.authSnapshot = snapshot
        authLock.unlock()
    }

    func currentAuthSnapshot() -> WifiBasicAuthSnapshot {
        authLock.lock()
        defer { authLock.unlock() }
        return authSnapshot
    }

    func start(preferredPort: UInt16, completion: @escaping @Sendable (Result<UInt16, Error>) -> Void) {
        queue.async {
            self.tryBindPort(candidate: preferredPort, attemptsRemaining: 16, completion: completion)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for (_, session) in self.openConnections {
                session.cancel()
            }
            self.openConnections.removeAll()
            try? FileManager.default.removeItem(at: self.batchesRootDirectory)
        }
    }

    private func tryBindPort(
        candidate: UInt16,
        attemptsRemaining: Int,
        completion: @escaping @Sendable (Result<UInt16, Error>) -> Void
    ) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true

        let nwPort: NWEndpoint.Port = (attemptsRemaining > 0)
            ? (NWEndpoint.Port(rawValue: candidate) ?? .any)
            : .any

        let newListener: NWListener
        do {
            newListener = try NWListener(using: params, on: nwPort)
        } catch {
            if attemptsRemaining > 0 {
                tryBindPort(candidate: candidate &+ 1, attemptsRemaining: attemptsRemaining - 1, completion: completion)
            } else {
                completion(.failure(error))
            }
            return
        }

        final class CallbackOnceBox: @unchecked Sendable {
            var done = false
        }
        let once = CallbackOnceBox()

        newListener.newConnectionHandler = { [weak self] nwConn in
            self?.acceptConnection(nwConn)
        }

        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !once.done else { return }
                once.done = true
                self.listener = newListener
                let actualPort = newListener?.port?.rawValue ?? candidate
                completion(.success(actualPort))
            case .failed(let err):
                newListener?.cancel()
                guard !once.done else { return }
                if attemptsRemaining > 0 {
                    once.done = true
                    self.tryBindPort(candidate: candidate &+ 1, attemptsRemaining: attemptsRemaining - 1, completion: completion)
                } else {
                    once.done = true
                    completion(.failure(err))
                }
            default:
                break
            }
        }

        newListener.start(queue: queue)
    }

    private func acceptConnection(_ connection: NWConnection) {
        let id = UUID()
        let session = WifiHTTPConnectionSession(
            id: id,
            connection: connection,
            queue: queue,
            batchesRootDirectory: batchesRootDirectory,
            authProvider: { [weak self] in
                self?.currentAuthSnapshot() ?? WifiBasicAuthSnapshot(enabled: false, username: "", password: "")
            },
            delegate: delegate,
            onClosed: { [weak self] closedID in
                self?.openConnections.removeValue(forKey: closedID)
            }
        )
        openConnections[id] = session
        session.start()
    }

    fileprivate func sanitizeIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
        return cleaned.isEmpty ? "default" : String(cleaned.prefix(80))
    }
}

// MARK: - Single TCP Connection Session (Streaming Upload & Download)

private final class WifiHTTPConnectionSession: @unchecked Sendable {
    private struct ParsedHTTPHead {
        let method: String
        let path: String
        let queryItems: [String: String]
        let headers: [String: String]
        let contentLength: Int64
    }

    private let id: UUID
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let batchesRootDirectory: URL
    private let authProvider: () -> WifiBasicAuthSnapshot
    private weak var delegate: WifiTransferManager?
    private let onClosed: (UUID) -> Void

    private var isClosed = false
    private var lastProgressReportTime: CFAbsoluteTime = 0

    init(
        id: UUID,
        connection: NWConnection,
        queue: DispatchQueue,
        batchesRootDirectory: URL,
        authProvider: @escaping () -> WifiBasicAuthSnapshot,
        delegate: WifiTransferManager?,
        onClosed: @escaping (UUID) -> Void
    ) {
        self.id = id
        self.connection = connection
        self.queue = queue
        self.batchesRootDirectory = batchesRootDirectory
        self.authProvider = authProvider
        self.delegate = delegate
        self.onClosed = onClosed
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        readNextRequest(leftoverBuffer: Data())
    }

    func cancel() {
        close()
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        onClosed(id)
    }

    // MARK: - Request Header Framing

    private func readNextRequest(leftoverBuffer: Data) {
        guard !isClosed else { return }

        if let markerRange = leftoverBuffer.range(of: Data("\r\n\r\n".utf8)) {
            let headerData = leftoverBuffer.subdata(in: 0..<markerRange.lowerBound)
            let initialBody = leftoverBuffer.subdata(in: markerRange.upperBound..<leftoverBuffer.count)
            guard let head = parseHTTPHead(from: headerData) else {
                sendSimpleResponse(statusCode: 400, statusText: "Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), keepAlive: false)
                return
            }
            dispatchRequest(head: head, initialBody: initialBody)
            return
        }

        if leftoverBuffer.count > 65_536 {
            sendSimpleResponse(statusCode: 431, statusText: "Request Header Fields Too Large", contentType: "text/plain", body: Data(), keepAlive: false)
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if error != nil {
                self.close()
                return
            }
            if let data, !data.isEmpty {
                var combined = leftoverBuffer
                combined.append(data)
                self.readNextRequest(leftoverBuffer: combined)
            } else if isComplete {
                self.close()
            } else {
                self.readNextRequest(leftoverBuffer: leftoverBuffer)
            }
        }
    }

    private func parseHTTPHead(from data: Data) -> ParsedHTTPHead? {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return nil }

        let method = parts[0].uppercased()
        let rawTarget = parts[1]

        var path = rawTarget
        var queryItems: [String: String] = [:]
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            let queryStr = String(rawTarget[rawTarget.index(after: qIdx)...])
            var comps = URLComponents()
            comps.percentEncodedQuery = queryStr
            for item in comps.queryItems ?? [] {
                queryItems[item.name] = item.value ?? ""
            }
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let contentLength = Int64(headers["content-length"] ?? "0") ?? 0
        return ParsedHTTPHead(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            contentLength: max(0, contentLength)
        )
    }

    // MARK: - Routing & Authentication

    private func dispatchRequest(head: ParsedHTTPHead, initialBody: Data) {
        let auth = authProvider()
        if !auth.verify(authorizationHeader: head.headers["authorization"]) {
            let unauthorizedBody = Data("需要输入访问账号与密码".utf8)
            sendSimpleResponse(
                statusCode: 401,
                statusText: "Unauthorized",
                contentType: "text/plain; charset=utf-8",
                extraHeaders: ["WWW-Authenticate": "Basic realm=\"FirstLove WiFi Transfer\", charset=\"UTF-8\""],
                body: unauthorizedBody,
                keepAlive: false
            )
            return
        }

        let keepAlive = (head.headers["connection"]?.lowercased() != "close")

        // 1. 流式分片上传路由（零内存暴涨直接写盘）
        if head.method == "POST" && head.path == "/api/uploadChunk" {
            handleStreamingChunkUpload(head: head, initialBody: initialBody, keepAlive: keepAlive)
            return
        }

        // 2. 其他常规路由：先读满小体积 Body（上限 2MB）
        guard head.contentLength <= 2 * 1024 * 1024 else {
            sendSimpleResponse(statusCode: 413, statusText: "Payload Too Large", contentType: "text/plain", body: Data(), keepAlive: false)
            return
        }

        collectSmallBody(expectedLength: Int(head.contentLength), current: initialBody) { [weak self] fullBody, remainingBuffer in
            guard let self, !self.isClosed else { return }
            self.routeStandardRequest(head: head, body: fullBody, leftoverForNextRequest: remainingBuffer, keepAlive: keepAlive)
        }
    }

    private func collectSmallBody(
        expectedLength: Int,
        current: Data,
        completion: @escaping (Data, Data) -> Void
    ) {
        if current.count >= expectedLength {
            let body = current.subdata(in: 0..<expectedLength)
            let rest = current.subdata(in: expectedLength..<current.count)
            completion(body, rest)
            return
        }

        let needed = expectedLength - current.count
        connection.receive(minimumIncompleteLength: 1, maximumLength: max(4096, needed)) { [weak self] chunk, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if error != nil {
                self.close()
                return
            }
            if let chunk, !chunk.isEmpty {
                var next = current
                next.append(chunk)
                self.collectSmallBody(expectedLength: expectedLength, current: next, completion: completion)
            } else if isComplete {
                self.close()
            } else {
                self.collectSmallBody(expectedLength: expectedLength, current: current, completion: completion)
            }
        }
    }

    // MARK: - Streaming Chunk Upload To Disk

    private func handleStreamingChunkUpload(head: ParsedHTTPHead, initialBody: Data, keepAlive: Bool) {
        let rawBatchId = head.queryItems["batchId"] ?? "default"
        let rawFileId = head.queryItems["fileId"] ?? "f0"
        let rawRelPath = head.queryItems["relativePath"] ?? "upload.cbz"
        let chunkIndex = Int(head.queryItems["chunkIndex"] ?? "0") ?? 0
        let totalSize = Int64(head.queryItems["totalSize"] ?? "0") ?? head.contentLength

        let safeBatchId = sanitizeToken(rawBatchId)
        let safeRelSegments = sanitizeRelativePathSegments(rawRelPath)
        guard !safeRelSegments.isEmpty else {
            sendJSONDictionary(["ok": false, "message": "无效的文件路径"], statusCode: 400, keepAlive: false)
            return
        }

        var targetFileURL = batchesRootDirectory.appendingPathComponent(safeBatchId, isDirectory: true)
        for idx in 0..<(safeRelSegments.count - 1) {
            targetFileURL.appendPathComponent(safeRelSegments[idx], isDirectory: true)
        }
        let parentDir = targetFileURL
        targetFileURL.appendPathComponent(safeRelSegments.last!, isDirectory: false)

        let fm = FileManager.default
        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if chunkIndex == 0 {
            if fm.fileExists(atPath: targetFileURL.path) {
                try? fm.removeItem(at: targetFileURL)
            }
            _ = fm.createFile(atPath: targetFileURL.path, contents: nil)
        } else if !fm.fileExists(atPath: targetFileURL.path) {
            _ = fm.createFile(atPath: targetFileURL.path, contents: nil)
        }

        guard let fileHandle = try? FileHandle(forWritingTo: targetFileURL) else {
            sendJSONDictionary(["ok": false, "message": "无法打开设备临时缓存文件"], statusCode: 500, keepAlive: false)
            return
        }

        let baseOffsetBeforeChunk: UInt64
        do {
            baseOffsetBeforeChunk = try fileHandle.seekToEnd()
        } catch {
            try? fileHandle.close()
            sendJSONDictionary(["ok": false, "message": "写入寻址失败"], statusCode: 500, keepAlive: false)
            return
        }

        let displayName = safeRelSegments.joined(separator: "/")
        let transferItemID = "\(safeBatchId)::\(sanitizeToken(rawFileId))"

        let expectedChunkBytes = head.contentLength
        let initialWriteCount = Int(min(Int64(initialBody.count), expectedChunkBytes))
        let leftoverAfterChunk = initialBody.count > initialWriteCount
            ? initialBody.subdata(in: initialWriteCount..<initialBody.count)
            : Data()

        if initialWriteCount > 0 {
            do {
                try fileHandle.write(contentsOf: initialBody.subdata(in: 0..<initialWriteCount))
            } catch {
                try? fileHandle.close()
                sendJSONDictionary(["ok": false, "message": "磁盘空间不足或写入失败"], statusCode: 500, keepAlive: false)
                return
            }
        }

        let initialWritten = Int64(initialWriteCount)
        reportUploadProgress(
            id: transferItemID,
            fileName: displayName,
            received: Int64(baseOffsetBeforeChunk) + initialWritten,
            total: totalSize,
            force: initialWritten >= expectedChunkBytes
        )

        streamRemainingChunkBytes(
            fileHandle: fileHandle,
            alreadyWrittenInChunk: initialWritten,
            expectedChunkBytes: expectedChunkBytes,
            baseFileOffset: Int64(baseOffsetBeforeChunk),
            totalFileSize: totalSize,
            transferItemID: transferItemID,
            displayName: displayName,
            leftoverAfterChunk: leftoverAfterChunk,
            keepAlive: keepAlive
        )
    }

    private func streamRemainingChunkBytes(
        fileHandle: FileHandle,
        alreadyWrittenInChunk: Int64,
        expectedChunkBytes: Int64,
        baseFileOffset: Int64,
        totalFileSize: Int64,
        transferItemID: String,
        displayName: String,
        leftoverAfterChunk: Data,
        keepAlive: Bool
    ) {
        if alreadyWrittenInChunk >= expectedChunkBytes {
            try? fileHandle.close()
            reportUploadProgress(
                id: transferItemID,
                fileName: displayName,
                received: baseFileOffset + alreadyWrittenInChunk,
                total: totalFileSize,
                force: true
            )
            sendJSONDictionary(
                ["ok": true],
                statusCode: 200,
                keepAlive: keepAlive,
                nextLeftover: leftoverAfterChunk
            )
            return
        }

        let remaining = expectedChunkBytes - alreadyWrittenInChunk
        let readCap = Int(min(Int64(262_144), remaining))

        connection.receive(minimumIncompleteLength: 1, maximumLength: readCap) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else {
                try? fileHandle.close()
                return
            }
            if error != nil {
                try? fileHandle.close()
                self.close()
                return
            }
            if let data, !data.isEmpty {
                do {
                    try fileHandle.write(contentsOf: data)
                } catch {
                    try? fileHandle.close()
                    self.sendJSONDictionary(["ok": false, "message": "磁盘写入失败"], statusCode: 500, keepAlive: false)
                    return
                }
                let updatedWritten = alreadyWrittenInChunk + Int64(data.count)
                self.reportUploadProgress(
                    id: transferItemID,
                    fileName: displayName,
                    received: baseFileOffset + updatedWritten,
                    total: totalFileSize,
                    force: updatedWritten >= expectedChunkBytes
                )
                self.streamRemainingChunkBytes(
                    fileHandle: fileHandle,
                    alreadyWrittenInChunk: updatedWritten,
                    expectedChunkBytes: expectedChunkBytes,
                    baseFileOffset: baseFileOffset,
                    totalFileSize: totalFileSize,
                    transferItemID: transferItemID,
                    displayName: displayName,
                    leftoverAfterChunk: leftoverAfterChunk,
                    keepAlive: keepAlive
                )
            } else if isComplete {
                try? fileHandle.close()
                self.close()
            } else {
                self.streamRemainingChunkBytes(
                    fileHandle: fileHandle,
                    alreadyWrittenInChunk: alreadyWrittenInChunk,
                    expectedChunkBytes: expectedChunkBytes,
                    baseFileOffset: baseFileOffset,
                    totalFileSize: totalFileSize,
                    transferItemID: transferItemID,
                    displayName: displayName,
                    leftoverAfterChunk: leftoverAfterChunk,
                    keepAlive: keepAlive
                )
            }
        }
    }

    private func reportUploadProgress(
        id: String,
        fileName: String,
        received: Int64,
        total: Int64,
        force: Bool
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - lastProgressReportTime) < 0.12 {
            return
        }
        lastProgressReportTime = now
        let mgr = delegate
        Task { @MainActor in
            mgr?.updateChunkProgress(id: id, fileName: fileName, received: received, total: total)
        }
    }

    // MARK: - Standard Routes Dispatcher

    private func routeStandardRequest(
        head: ParsedHTTPHead,
        body: Data,
        leftoverForNextRequest: Data,
        keepAlive: Bool
    ) {
        switch (head.method, head.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            sendSimpleResponse(
                statusCode: 200,
                statusText: "OK",
                contentType: "text/html; charset=utf-8",
                extraHeaders: ["Cache-Control": "no-cache"],
                body: WifiTransferWebUI.htmlData,
                keepAlive: keepAlive,
                nextLeftover: leftoverForNextRequest
            )

        case ("GET", "/favicon.ico"):
            sendSimpleResponse(
                statusCode: 204,
                statusText: "No Content",
                contentType: "image/x-icon",
                body: Data(),
                keepAlive: keepAlive,
                nextLeftover: leftoverForNextRequest
            )

        case ("GET", "/api/cover"):
            let targetID = head.queryItems["id"] ?? ""
            if let jpeg = LocalMangaLibraryManager.shared.coverJPEGData(for: targetID) {
                sendSimpleResponse(
                    statusCode: 200,
                    statusText: "OK",
                    contentType: "image/jpeg",
                    extraHeaders: ["Cache-Control": "public, max-age=120"],
                    body: jpeg,
                    keepAlive: keepAlive,
                    nextLeftover: leftoverForNextRequest
                )
            } else {
                sendSimpleResponse(
                    statusCode: 404,
                    statusText: "Not Found",
                    contentType: "text/plain",
                    body: Data(),
                    keepAlive: keepAlive,
                    nextLeftover: leftoverForNextRequest
                )
            }

        case ("GET", "/api/library"):
            let mgr = delegate
            Task { @MainActor in
                let json = mgr?.buildLibraryJSONData() ?? Data("{}".utf8)
                self.queue.async {
                    self.sendSimpleResponse(
                        statusCode: 200,
                        statusText: "OK",
                        contentType: "application/json; charset=utf-8",
                        extraHeaders: ["Cache-Control": "no-store"],
                        body: json,
                        keepAlive: keepAlive,
                        nextLeftover: leftoverForNextRequest
                    )
                }
            }

        case ("POST", "/api/finalizeBatch"):
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let rawBatchId = (json["batchId"] as? String) ?? ""
            let safeBatchId = sanitizeToken(rawBatchId)
            let batchDir = batchesRootDirectory.appendingPathComponent(safeBatchId, isDirectory: true)
            let targetRecordId = json["targetRecordId"] as? String
            let mergeAsCollection = (json["mergeAsCollection"] as? Bool) ?? false
            let collectionTitle = json["collectionTitle"] as? String

            let mgr = delegate
            Task { @MainActor in
                guard let mgr else { return }
                let outcome = await mgr.finalizeUploadedBatch(
                    batchId: safeBatchId,
                    batchDir: batchDir,
                    targetRecordId: targetRecordId,
                    mergeAsCollection: mergeAsCollection,
                    collectionTitle: collectionTitle
                )
                self.queue.async {
                    self.sendSimpleResponse(
                        statusCode: outcome.statusCode,
                        statusText: outcome.ok ? "OK" : "Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: outcome.responseData,
                        keepAlive: keepAlive,
                        nextLeftover: leftoverForNextRequest
                    )
                }
            }

        case ("POST", "/api/rename"):
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let recordId = (json["recordId"] as? String) ?? ""
            let newTitle = (json["newTitle"] as? String) ?? ""
            let mgr = delegate
            Task { @MainActor in
                guard let mgr else { return }
                let res = mgr.handleRename(recordId: recordId, newTitle: newTitle)
                self.queue.async {
                    self.sendSimpleResponse(
                        statusCode: res.statusCode,
                        statusText: res.ok ? "OK" : "Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: res.responseData,
                        keepAlive: keepAlive,
                        nextLeftover: leftoverForNextRequest
                    )
                }
            }

        case ("POST", "/api/setCover"):
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let recordId = (json["recordId"] as? String) ?? ""
            let volumeId = (json["volumeId"] as? String) ?? ""
            let mgr = delegate
            Task { @MainActor in
                guard let mgr else { return }
                let res = mgr.handleSetCover(recordId: recordId, volumeId: volumeId)
                self.queue.async {
                    self.sendSimpleResponse(
                        statusCode: res.statusCode,
                        statusText: res.ok ? "OK" : "Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: res.responseData,
                        keepAlive: keepAlive,
                        nextLeftover: leftoverForNextRequest
                    )
                }
            }

        case ("POST", "/api/delete"):
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let recordId = (json["recordId"] as? String) ?? ""
            let volumeId = json["volumeId"] as? String
            let mgr = delegate
            Task { @MainActor in
                guard let mgr else { return }
                let res = mgr.handleDelete(recordId: recordId, volumeId: volumeId)
                self.queue.async {
                    self.sendSimpleResponse(
                        statusCode: res.statusCode,
                        statusText: res.ok ? "OK" : "Not Found",
                        contentType: "application/json; charset=utf-8",
                        body: res.responseData,
                        keepAlive: keepAlive,
                        nextLeftover: leftoverForNextRequest
                    )
                }
            }

        case ("GET", "/api/download"):
            let recordId = head.queryItems["recordId"] ?? ""
            let volumeId = head.queryItems["volumeId"]
            let mgr = delegate
            Task { @MainActor in
                let target = await mgr?.prepareDownloadTarget(recordId: recordId, volumeId: volumeId)
                self.queue.async {
                    guard let target else {
                        self.sendSimpleResponse(
                            statusCode: 404,
                            statusText: "Not Found",
                            contentType: "text/plain; charset=utf-8",
                            body: Data("未找到目标漫画文件".utf8),
                            keepAlive: false
                        )
                        return
                    }
                    self.streamFileDownload(
                        fileURL: target.fileURL,
                        downloadFileName: target.downloadFileName,
                        deleteAfterSend: target.deleteAfterSend
                    )
                }
            }

        default:
            sendSimpleResponse(
                statusCode: 404,
                statusText: "Not Found",
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found".utf8),
                keepAlive: keepAlive,
                nextLeftover: leftoverForNextRequest
            )
        }
    }

    // MARK: - Response & File Streaming Writers

    private func sendJSONDictionary(
        _ dict: [String: Any],
        statusCode: Int,
        keepAlive: Bool,
        nextLeftover: Data = Data()
    ) {
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [])) ?? Data("{}".utf8)
        sendSimpleResponse(
            statusCode: statusCode,
            statusText: statusCode == 200 ? "OK" : "Error",
            contentType: "application/json; charset=utf-8",
            body: data,
            keepAlive: keepAlive,
            nextLeftover: nextLeftover
        )
    }

    private func sendSimpleResponse(
        statusCode: Int,
        statusText: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        keepAlive: Bool,
        nextLeftover: Data = Data()
    ) {
        guard !isClosed else { return }

        var headerLines: [String] = [
            "HTTP/1.1 \(statusCode) \(statusText)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: \(keepAlive ? "keep-alive" : "close")",
        ]
        for (k, v) in extraHeaders {
            headerLines.append("\(k): \(v)")
        }
        headerLines.append("")
        headerLines.append("")

        var payload = Data(headerLines.joined(separator: "\r\n").utf8)
        payload.append(body)

        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil || !keepAlive {
                self.close()
            } else {
                self.readNextRequest(leftoverBuffer: nextLeftover)
            }
        })
    }

    private func streamFileDownload(
        fileURL: URL,
        downloadFileName: String,
        deleteAfterSend: Bool
    ) {
        let cleanup = {
            if deleteAfterSend {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }

        guard !isClosed,
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value,
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            cleanup()
            close()
            return
        }

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let encodedName = downloadFileName.addingPercentEncoding(withAllowedCharacters: allowed) ?? "manga.cbz"
        let ext = (downloadFileName as NSString).pathExtension
        let asciiFallback = ext.isEmpty ? "manga.zip" : "manga.\(ext)"

        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: application/octet-stream",
            "Content-Length: \(fileSize)",
            "Content-Disposition: attachment; filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encodedName)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] err in
            guard let self, err == nil, !self.isClosed else {
                try? handle.close()
                cleanup()
                self?.close()
                return
            }
            self.sendNextFileChunk(handle: handle, cleanup: cleanup)
        })
    }

    private func sendNextFileChunk(handle: FileHandle, cleanup: @escaping () -> Void) {
        guard !isClosed else {
            try? handle.close()
            cleanup()
            return
        }

        let chunk: Data?
        do {
            chunk = try handle.read(upToCount: 524_288) // 512 KB
        } catch {
            try? handle.close()
            cleanup()
            close()
            return
        }

        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            cleanup()
            close()
            return
        }

        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            guard let self, err == nil, !self.isClosed else {
                try? handle.close()
                cleanup()
                self?.close()
                return
            }
            self.sendNextFileChunk(handle: handle, cleanup: cleanup)
        })
    }

    // MARK: - Path & Token Sanitization

    private func sanitizeToken(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
        return cleaned.isEmpty ? "item" : String(cleaned.prefix(80))
    }

    private func sanitizeRelativePathSegments(_ rawPath: String) -> [String] {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        let rawSegments = normalized.split(separator: "/").map(String.init)
        let illegalChars = CharacterSet(charactersIn: ":*?\"<>|\r\n\t\0")

        var safeSegments: [String] = []
        for seg in rawSegments {
            let trimmed = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", trimmed != "__MACOSX" else {
                continue
            }
            let cleaned = trimmed.components(separatedBy: illegalChars).joined(separator: "_")
            if !cleaned.isEmpty && !cleaned.hasPrefix(".") {
                safeSegments.append(cleaned)
            }
        }
        return safeSegments
    }
}
