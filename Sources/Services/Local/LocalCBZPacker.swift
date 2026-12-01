import Foundation

/// 零第三方依赖无损流式 ZIP / CBZ 归档打包器（Method 0 STORED）
///
/// 设计目标：
/// - 专为漫画图片（JPG / PNG / WebP / AVIF / HEIC）或已压缩分卷打包设计：采用 STORED 零重压缩直通写入，无画质损耗、极速生成；
/// - 基于 `FileHandle` 256KB 分块流式读写与增量 CRC32 计算，打包数百 MB 散图文件夹时内存峰值恒定 < 2 MB；
/// - 写入 UTF-8 通用位标志（Bit 11 = 0x0800），完美保留中文/日文/韩文话数子目录名，供 `LocalZipArchiveReader` 自动分话。
public enum LocalCBZPacker {
    public static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif", "avif",
    ]

    public enum PackError: LocalizedError {
        case noImagesFound
        case noFilesFound
        case cannotCreateArchive
        case archiveTooLarge

        public var errorDescription: String? {
            switch self {
            case .noImagesFound:
                return "文件夹中未检测到受支持的漫画图片（JPG/PNG/WebP/HEIC/AVIF 等）"
            case .noFilesFound:
                return "没有可打包的文件"
            case .cannotCreateArchive:
                return "无法创建目标压缩归档文件"
            case .archiveTooLarge:
                return "单个打包归档超过标准 4GB ZIP 上限，请分卷上传"
            }
        }
    }

    private struct CentralDirRecord {
        let relativePathBytes: [UInt8]
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    // MARK: - Public APIs

    /// 判断某个目录（递归）是否包含可识别的漫画散图文件
    public static func containsSupportedImages(in directoryURL: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            if supportedImageExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    /// 将包含散装漫画图片（支持单层或「第1话/001.jpg」多层子文件夹）的目录无损封装为 `.cbz`
    /// - Returns: 打包进入归档的图片总页数
    @discardableResult
    public static func packImageDirectoryToCBZ(
        sourceDirectory: URL,
        outputURL: URL
    ) throws -> Int {
        let fm = FileManager.default
        let baseStandardized = sourceDirectory.standardizedFileURL
        let basePrefix = baseStandardized.path.hasSuffix("/")
            ? baseStandardized.path
            : baseStandardized.path + "/"

        guard let enumerator = fm.enumerator(
            at: baseStandardized,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw PackError.noImagesFound
        }

        var items: [(fileURL: URL, archivePath: String)] = []
        for case let rawURL as URL in enumerator {
            let fileURL = rawURL.standardizedFileURL
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }

            let ext = fileURL.pathExtension.lowercased()
            guard supportedImageExtensions.contains(ext) else { continue }

            let fullPath = fileURL.path
            guard fullPath.hasPrefix(basePrefix) else { continue }
            let rel = String(fullPath.dropFirst(basePrefix.count))
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty, !rel.contains("__MACOSX") else { continue }

            items.append((fileURL, rel))
        }

        guard !items.isEmpty else {
            throw PackError.noImagesFound
        }

        items.sort {
            $0.archivePath.localizedStandardCompare($1.archivePath) == .orderedAscending
        }

        try writeStoredZip(entries: items, to: outputURL)
        return items.count
    }

    /// 将一组任意文件（例如多卷归档文件导出下载）无损打包为一个 `.zip`
    public static func packFilesToZip(
        entries: [(fileURL: URL, archiveFileName: String)],
        outputURL: URL
    ) throws {
        let valid = entries.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        guard !valid.isEmpty else {
            throw PackError.noFilesFound
        }
        let mapped = valid.map { ($0.fileURL, $0.archiveFileName.replacingOccurrences(of: "/", with: "_")) }
        try writeStoredZip(entries: mapped, to: outputURL)
    }

    // MARK: - Core Stream ZIP Writer

    private static func writeStoredZip(
        entries: [(fileURL: URL, archivePath: String)],
        to outputURL: URL
    ) throws {
        let fm = FileManager.default
        let parentDir = outputURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: outputURL.path) {
            try? fm.removeItem(at: outputURL)
        }
        guard fm.createFile(atPath: outputURL.path, contents: nil),
              let outHandle = try? FileHandle(forWritingTo: outputURL) else {
            throw PackError.cannotCreateArchive
        }

        var succeeded = false
        defer {
            try? outHandle.close()
            if !succeeded {
                try? fm.removeItem(at: outputURL)
            }
        }

        let (dosTime, dosDate) = currentDOSTimestamp()
        var centralRecords: [CentralDirRecord] = []
        centralRecords.reserveCapacity(min(entries.count, 65535))
        var currentOffset: UInt64 = 0

        for item in entries {
            guard centralRecords.count < 65535 else { break }

            let attrs = try fm.attributesOfItem(atPath: item.fileURL.path)
            let fileSize64 = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            guard fileSize64 <= UInt64(UInt32.max),
                  currentOffset <= UInt64(UInt32.max) else {
                throw PackError.archiveTooLarge
            }

            let crc = try computeCRC32(of: item.fileURL)
            let pathBytes = Array(item.archivePath.utf8)
            let fileSize32 = UInt32(fileSize64)
            let localOffset32 = UInt32(currentOffset)

            // Local File Header (30 bytes + filename)
            var localHeader = Data(capacity: 30 + pathBytes.count)
            localHeader.appendUInt32LE(0x04034B50)         // Local file header signature
            localHeader.appendUInt16LE(20)                 // Version needed to extract (2.0)
            localHeader.appendUInt16LE(0x0800)             // General purpose bit flag (UTF-8)
            localHeader.appendUInt16LE(0)                  // Compression method: 0 = STORED
            localHeader.appendUInt16LE(dosTime)
            localHeader.appendUInt16LE(dosDate)
            localHeader.appendUInt32LE(crc)
            localHeader.appendUInt32LE(fileSize32)         // Compressed size
            localHeader.appendUInt32LE(fileSize32)         // Uncompressed size
            localHeader.appendUInt16LE(UInt16(pathBytes.count))
            localHeader.appendUInt16LE(0)                  // Extra field length
            localHeader.append(contentsOf: pathBytes)

            try outHandle.write(contentsOf: localHeader)
            currentOffset += UInt64(localHeader.count)

            // Stream file payload in 256KB chunks
            let written = try copyStream(from: item.fileURL, to: outHandle)
            currentOffset += written

            centralRecords.append(
                CentralDirRecord(
                    relativePathBytes: pathBytes,
                    crc32: crc,
                    size: fileSize32,
                    localHeaderOffset: localOffset32,
                    dosTime: dosTime,
                    dosDate: dosDate
                )
            )
        }

        guard currentOffset <= UInt64(UInt32.max) else {
            throw PackError.archiveTooLarge
        }

        let centralDirOffset32 = UInt32(currentOffset)
        var centralDirSize: UInt64 = 0

        for rec in centralRecords {
            var cdEntry = Data(capacity: 46 + rec.relativePathBytes.count)
            cdEntry.appendUInt32LE(0x02014B50)             // Central directory file header signature
            cdEntry.appendUInt16LE(20)                     // Version made by
            cdEntry.appendUInt16LE(20)                     // Version needed to extract
            cdEntry.appendUInt16LE(0x0800)                 // UTF-8 flag
            cdEntry.appendUInt16LE(0)                      // STORED
            cdEntry.appendUInt16LE(rec.dosTime)
            cdEntry.appendUInt16LE(rec.dosDate)
            cdEntry.appendUInt32LE(rec.crc32)
            cdEntry.appendUInt32LE(rec.size)
            cdEntry.appendUInt32LE(rec.size)
            cdEntry.appendUInt16LE(UInt16(rec.relativePathBytes.count))
            cdEntry.appendUInt16LE(0)                      // Extra field length
            cdEntry.appendUInt16LE(0)                      // File comment length
            cdEntry.appendUInt16LE(0)                      // Disk number start
            cdEntry.appendUInt16LE(0)                      // Internal file attributes
            cdEntry.appendUInt32LE(0)                      // External file attributes
            cdEntry.appendUInt32LE(rec.localHeaderOffset)
            cdEntry.append(contentsOf: rec.relativePathBytes)

            try outHandle.write(contentsOf: cdEntry)
            centralDirSize += UInt64(cdEntry.count)
        }

        guard centralDirSize <= UInt64(UInt32.max) else {
            throw PackError.archiveTooLarge
        }

        // End of Central Directory Record (22 bytes)
        let entryCount16 = UInt16(centralRecords.count)
        var eocd = Data(capacity: 22)
        eocd.appendUInt32LE(0x06054B50)
        eocd.appendUInt16LE(0)                             // Number of this disk
        eocd.appendUInt16LE(0)                             // Disk where central directory starts
        eocd.appendUInt16LE(entryCount16)
        eocd.appendUInt16LE(entryCount16)
        eocd.appendUInt32LE(UInt32(centralDirSize))
        eocd.appendUInt32LE(centralDirOffset32)
        eocd.appendUInt16LE(0)                             // Comment length

        try outHandle.write(contentsOf: eocd)
        succeeded = true
    }

    private static func copyStream(from sourceURL: URL, to outHandle: FileHandle) throws -> UInt64 {
        let inHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? inHandle.close() }

        var totalWritten: UInt64 = 0
        let chunkSize = 262_144 // 256 KB
        while true {
            var shouldBreak = false
            var loopError: Error?
            autoreleasepool {
                do {
                    if let chunk = try inHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                        try outHandle.write(contentsOf: chunk)
                        totalWritten += UInt64(chunk.count)
                    } else {
                        shouldBreak = true
                    }
                } catch {
                    loopError = error
                    shouldBreak = true
                }
            }
            if let loopError { throw loopError }
            if shouldBreak { break }
        }
        return totalWritten
    }

    // MARK: - IEEE 802.3 CRC-32

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c >>= 1
                }
            }
            return c
        }
    }()

    private static func computeCRC32(of fileURL: URL) throws -> UInt32 {
        let inHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? inHandle.close() }

        var crc: UInt32 = 0xFFFFFFFF
        let chunkSize = 262_144
        let table = crc32Table

        while true {
            var done = false
            var readErr: Error?
            autoreleasepool {
                do {
                    if let chunk = try inHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                        chunk.withUnsafeBytes { rawBuf in
                            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                            var localCRC = crc
                            for idx in 0..<rawBuf.count {
                                let tableIdx = Int((localCRC ^ UInt32(base[idx])) & 0xFF)
                                localCRC = table[tableIdx] ^ (localCRC >> 8)
                            }
                            crc = localCRC
                        }
                    } else {
                        done = true
                    }
                } catch {
                    readErr = error
                    done = true
                }
            }
            if let readErr { throw readErr }
            if done { break }
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func currentDOSTimestamp() -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = max(1980, min(2107, comps.year ?? 2026)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0)) / 2

        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
