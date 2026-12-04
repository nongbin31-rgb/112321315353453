import CryptoKit
import Foundation

/// 远端 WebDAV ZIP / CBZ / EPUB 的持久化索引快照
public struct WebDAVZipIndex: Codable, Sendable {
    public let serverID: String
    public let remotePath: String
    public let fileSize: UInt64
    public let eTag: String
    public let entries: [LocalZipImageEntry]
    public let indexedAt: Date
}

/// 基于 HTTP Range (206 Partial Content) 的 WebDAV 压缩包零整包下载流式读取引擎
/// 工作流：
/// 1. 读文件尾部 <=64KB 定位 EOCD (支持 ZIP64 Locator + Record)；
/// 2. 仅 Range 拉取 Central Directory 建立全书图片条目表并落盘缓存；
/// 3. 阅读翻页时单次 RTT 投机 Range 读取 Local Header + 图片分片并原位解压。
public actor WebDAVZipStreamer {
    public static let shared = WebDAVZipStreamer()

    private var memoryIndices: [String: WebDAVZipIndex] = [:]
    private var inFlightIndexTasks: [String: Task<WebDAVZipIndex, Error>] = [:]
    private let cacheDirectory: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = caches.appendingPathComponent("WebDAVZipIndices", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheDirectory = dir
    }

    // MARK: - 索引加载（内存 -> 磁盘缓存 -> HTTP Range 远程解析）

    public func loadIndex(
        serverID: String,
        remotePath: String,
        knownSize: Int64 = 0,
        knownETag: String = ""
    ) async throws -> WebDAVZipIndex {
        let normPath = WebDAVEndpoint.normalizeRelativePath(remotePath)
        let key = cacheKey(serverID: serverID, remotePath: normPath)

        // 1. 先检查是否已从配置关闭 Range
        if let config = WebDAVServerStore.snapshotConfig(for: serverID), !config.supportRangeRequest {
            throw WebDAVClientError.rangeNotSupported(detail: "当前服务器已关闭「流式阅读 (HTTP Range)」开关，请在服务器配置中开启")
        }

        // 2. 确定目标文件大小（用于校验缓存新鲜度与定位 EOCD）
        var resolvedSize = UInt64(max(0, knownSize))
        var resolvedETag = knownETag
        if resolvedSize == 0 {
            let stat = try await WebDAVClient.shared.statFile(serverID: serverID, relativePath: normPath)
            guard stat.size >= 22 else {
                throw WebDAVClientError.invalidArchive("远端压缩包体积异常（\(stat.size) B）")
            }
            resolvedSize = UInt64(stat.size)
            if resolvedETag.isEmpty {
                resolvedETag = stat.eTag
            }
        }

        // 3. 命中内存或磁盘索引缓存（文件大小与 ETag 一致即秒开）
        if let mem = memoryIndices[key],
           mem.fileSize == resolvedSize,
           (resolvedETag.isEmpty || mem.eTag.isEmpty || mem.eTag == resolvedETag) {
            return mem
        }

        if let disk = loadDiskIndex(forKey: key),
           disk.fileSize == resolvedSize,
           (resolvedETag.isEmpty || disk.eTag.isEmpty || disk.eTag == resolvedETag) {
            memoryIndices[key] = disk
            return disk
        }

        // 4. 合并同一压缩包的并发索引请求
        if let existingTask = inFlightIndexTasks[key] {
            return try await existingTask.value
        }

        let task = Task<WebDAVZipIndex, Error> {
            let built = try await Self.fetchAndParseRemoteIndex(
                serverID: serverID,
                remotePath: normPath,
                fileSize: resolvedSize,
                eTag: resolvedETag
            )
            return built
        }
        inFlightIndexTasks[key] = task

        do {
            let built = try await task.value
            inFlightIndexTasks.removeValue(forKey: key)
            memoryIndices[key] = built
            saveDiskIndex(built, forKey: key)
            return built
        } catch {
            inFlightIndexTasks.removeValue(forKey: key)
            throw error
        }
    }

    public func clearAllCachedIndices() {
        memoryIndices.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    // MARK: - 单页图片流式提取

    public func extractPageData(target: WebDAVZipEntryTarget) async throws -> Data {
        let entry = target.entry
        guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else {
            throw LocalZipArchiveReader.ZipError.unsupportedCompression(entry.compressionMethod)
        }
        guard entry.compressedSize > 0, entry.compressedSize <= 96 * 1024 * 1024 else {
            throw WebDAVClientError.invalidArchive("单页条目体积无效（\(entry.compressedSize) B）")
        }

        // 确定安全上界，避免尾页越界
        let knownFileSize = target.archiveFileSize
        // 单次 RTT 投机读取：LocalHeader(30B) + filename + 常见 extra(<=384B) + compressedSize
        let pathUTF8Len = entry.path.utf8.count
        let headerReserve = 30 + max(384, pathUTF8Len * 2 + 256)
        var requestedLen = UInt64(headerReserve) + entry.compressedSize
        if knownFileSize > entry.localHeaderOffset {
            requestedLen = min(requestedLen, knownFileSize - entry.localHeaderOffset)
        }

        let initialChunk = try await WebDAVClient.shared.fetchRange(
            serverID: target.serverID,
            relativePath: target.archivePath,
            offset: entry.localHeaderOffset,
            length: Int(requestedLen)
        )

        guard initialChunk.count >= 30,
              Self.readUInt32(initialChunk, at: 0) == 0x04034b50 else {
            throw WebDAVClientError.invalidArchive("未定位到有效的 ZIP Local File Header")
        }

        let localNameLen = Int(Self.readUInt16(initialChunk, at: 26))
        let localExtraLen = Int(Self.readUInt16(initialChunk, at: 28))
        let relDataOffset = 30 + localNameLen + localExtraLen
        let compLen = Int(entry.compressedSize)

        let compressedData: Data
        if relDataOffset + compLen <= initialChunk.count {
            compressedData = initialChunk.subdata(in: relDataOffset..<(relDataOffset + compLen))
        } else {
            // Extra Field 罕见超长时的精确补拉回退
            let exactOffset = entry.localHeaderOffset + UInt64(relDataOffset)
            compressedData = try await WebDAVClient.shared.fetchRange(
                serverID: target.serverID,
                relativePath: target.archivePath,
                offset: exactOffset,
                length: compLen
            )
        }

        switch entry.compressionMethod {
        case 0:
            return compressedData
        case 8:
            return try LocalZipArchiveReader.inflateRawDeflate(
                compressedData,
                expectedSize: Int(entry.uncompressedSize)
            )
        default:
            throw LocalZipArchiveReader.ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    // MARK: - 远程 EOCD / Central Directory 解析实现

    private static func fetchAndParseRemoteIndex(
        serverID: String,
        remotePath: String,
        fileSize: UInt64,
        eTag: String
    ) async throws -> WebDAVZipIndex {
        guard fileSize >= 22 else {
            throw WebDAVClientError.invalidArchive("压缩包文件过小，无法识别为 ZIP / CBZ")
        }

        // 1. 拉取文件末尾最多 65557 字节查找 EOCD
        let tailLen = Int(min(fileSize, 65557))
        let tailOffset = fileSize - UInt64(tailLen)
        let tailData = try await WebDAVClient.shared.fetchRange(
            serverID: serverID,
            relativePath: remotePath,
            offset: tailOffset,
            length: tailLen
        )

        guard let eocdRelPos = findSignatureBackward(in: tailData, signature: 0x06054b50) else {
            throw WebDAVClientError.invalidArchive("未找到 ZIP End of Central Directory 记录（请确认不是 RAR/7z 改名）")
        }

        let totalEntries16 = readUInt16(tailData, at: eocdRelPos + 10)
        let cdSize32 = readUInt32(tailData, at: eocdRelPos + 12)
        let cdOffset32 = readUInt32(tailData, at: eocdRelPos + 16)

        var totalEntries = UInt64(totalEntries16)
        var cdSize = UInt64(cdSize32)
        var cdOffset = UInt64(cdOffset32)

        // 2. 兼容 4GB+ 大包的 ZIP64 Locator & EOCD64
        if totalEntries16 == 0xFFFF || cdSize32 == 0xFFFFFFFF || cdOffset32 == 0xFFFFFFFF {
            let eocdAbsPos = tailOffset + UInt64(eocdRelPos)
            guard eocdAbsPos >= 20 else {
                throw WebDAVClientError.invalidArchive("ZIP64 Locator 位置无效")
            }
            let locator: Data
            if eocdRelPos >= 20 {
                locator = tailData.subdata(in: (eocdRelPos - 20)..<eocdRelPos)
            } else {
                locator = try await WebDAVClient.shared.fetchRange(
                    serverID: serverID,
                    relativePath: remotePath,
                    offset: eocdAbsPos - 20,
                    length: 20
                )
            }
            guard locator.count == 20, readUInt32(locator, at: 0) == 0x07064b50 else {
                throw WebDAVClientError.invalidArchive("ZIP64 End of Central Directory Locator 校验失败")
            }
            let zip64EocdOffset = readUInt64(locator, at: 8)
            guard zip64EocdOffset + 56 <= fileSize else {
                throw WebDAVClientError.invalidArchive("ZIP64 EOCD 偏移越界")
            }
            let z64 = try await WebDAVClient.shared.fetchRange(
                serverID: serverID,
                relativePath: remotePath,
                offset: zip64EocdOffset,
                length: 56
            )
            guard z64.count == 56, readUInt32(z64, at: 0) == 0x06064b50 else {
                throw WebDAVClientError.invalidArchive("ZIP64 End of Central Directory 记录无效")
            }
            totalEntries = readUInt64(z64, at: 32)
            cdSize = readUInt64(z64, at: 40)
            cdOffset = readUInt64(z64, at: 48)
        }

        guard cdSize > 0, cdOffset + cdSize <= fileSize, cdSize <= 64 * 1024 * 1024 else {
            throw WebDAVClientError.invalidArchive("Central Directory 目录表偏移或大小异常")
        }

        // 3. 一次 Range 请求拉取全部 Central Directory 索引
        let cdData = try await WebDAVClient.shared.fetchRange(
            serverID: serverID,
            relativePath: remotePath,
            offset: cdOffset,
            length: Int(cdSize)
        )

        var entries: [LocalZipImageEntry] = []
        var cursor = 0
        var parsedCount: UInt64 = 0

        while cursor + 46 <= cdData.count && parsedCount < totalEntries {
            guard readUInt32(cdData, at: cursor) == 0x02014b50 else {
                break
            }

            let compressionMethod = readUInt16(cdData, at: cursor + 10)
            var compSize = UInt64(readUInt32(cdData, at: cursor + 20))
            var uncompSize = UInt64(readUInt32(cdData, at: cursor + 24))
            let nameLen = Int(readUInt16(cdData, at: cursor + 28))
            let extraLen = Int(readUInt16(cdData, at: cursor + 30))
            let commentLen = Int(readUInt16(cdData, at: cursor + 32))
            var localHeaderOffset = UInt64(readUInt32(cdData, at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextCursor = extraStart + extraLen + commentLen
            guard nextCursor <= cdData.count else { break }

            let nameBytes = cdData.subdata(in: nameStart..<extraStart)
            let rawPath = LocalZipArchiveReader.decodeEntryPath(nameBytes)

            if extraLen >= 4,
               (uncompSize == 0xFFFFFFFF || compSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF) {
                var ePos = extraStart
                let extraEnd = extraStart + extraLen
                while ePos + 4 <= extraEnd {
                    let headerID = readUInt16(cdData, at: ePos)
                    let dataSize = Int(readUInt16(cdData, at: ePos + 2))
                    let fieldStart = ePos + 4
                    let fieldEnd = fieldStart + dataSize
                    if fieldEnd > extraEnd { break }
                    if headerID == 0x0001 {
                        var fCursor = fieldStart
                        if uncompSize == 0xFFFFFFFF, fCursor + 8 <= fieldEnd {
                            uncompSize = readUInt64(cdData, at: fCursor)
                            fCursor += 8
                        }
                        if compSize == 0xFFFFFFFF, fCursor + 8 <= fieldEnd {
                            compSize = readUInt64(cdData, at: fCursor)
                            fCursor += 8
                        }
                        if localHeaderOffset == 0xFFFFFFFF, fCursor + 8 <= fieldEnd {
                            localHeaderOffset = readUInt64(cdData, at: fCursor)
                        }
                        break
                    }
                    ePos = fieldEnd
                }
            }

            let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
            if LocalZipArchiveReader.isValidImagePath(normalized),
               (compressionMethod == 0 || compressionMethod == 8),
               compSize > 0 {
                let components = normalized.split(separator: "/").map(String.init)
                let fileName = components.last ?? normalized
                let folderName = components.count >= 2 ? components.dropLast().joined(separator: "/") : ""
                entries.append(
                    LocalZipImageEntry(
                        path: normalized,
                        folderName: folderName,
                        fileName: fileName,
                        compressionMethod: compressionMethod,
                        compressedSize: compSize,
                        uncompressedSize: uncompSize,
                        localHeaderOffset: localHeaderOffset
                    )
                )
            }

            cursor = nextCursor
            parsedCount += 1
        }

        entries.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !entries.isEmpty else {
            throw WebDAVClientError.invalidArchive("压缩包中未检测到受支持的图片（JPG / PNG / WebP 等）")
        }

        return WebDAVZipIndex(
            serverID: serverID,
            remotePath: remotePath,
            fileSize: fileSize,
            eTag: eTag,
            entries: entries,
            indexedAt: Date()
        )
    }

    // MARK: - 磁盘持久化辅助

    private func cacheKey(serverID: String, remotePath: String) -> String {
        let raw = "\(serverID)::\(remotePath)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func loadDiskIndex(forKey key: String) -> WebDAVZipIndex? {
        let url = cacheDirectory.appendingPathComponent("\(key).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WebDAVZipIndex.self, from: data)
    }

    private func saveDiskIndex(_ index: WebDAVZipIndex, forKey key: String) {
        let url = cacheDirectory.appendingPathComponent("\(key).json")
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 二进制解析辅助

    private static func findSignatureBackward(in data: Data, signature: UInt32) -> Int? {
        guard data.count >= 22 else { return nil }
        let b0 = UInt8(signature & 0xFF)
        let b1 = UInt8((signature >> 8) & 0xFF)
        let b2 = UInt8((signature >> 16) & 0xFF)
        let b3 = UInt8((signature >> 24) & 0xFF)

        var idx = data.count - 22
        while idx >= 0 {
            if data[idx] == b0 && data[idx + 1] == b1 && data[idx + 2] == b2 && data[idx + 3] == b3 {
                return idx
            }
            if idx == 0 { break }
            idx -= 1
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        let low = UInt64(readUInt32(data, at: offset))
        let high = UInt64(readUInt32(data, at: offset + 4))
        return low | (high << 32)
    }
}
