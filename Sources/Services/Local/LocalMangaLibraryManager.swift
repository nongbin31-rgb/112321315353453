import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// 本地导入漫画文件格式
public enum LocalMangaFormat: String, Codable, Equatable, Sendable {
    case cbz = "cbz"
    case zip = "zip"
    case pdf = "pdf"
    case epub = "epub"

    public var displayTag: String {
        rawValue.uppercased()
    }

    public static func detect(from url: URL) -> LocalMangaFormat? {
        switch url.pathExtension.lowercased() {
        case "cbz": return .cbz
        case "zip": return .zip
        case "pdf": return .pdf
        case "epub": return .epub
        default: return nil
        }
    }

    /// 当文件无后缀或被外部重命名时，按文件头魔数兜底识别（PDF / ZIP）
    public static func detectWithMagicFallback(from url: URL) -> LocalMangaFormat? {
        if let byExt = detect(from: url) {
            return byExt
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count >= 4 else { return nil }
        let bytes = [UInt8](header)
        if bytes == [0x25, 0x50, 0x44, 0x46] { // %PDF
            return .pdf
        }
        if bytes[0] == 0x50 && bytes[1] == 0x4B { // PK (ZIP/CBZ/EPUB)
            return .zip
        }
        return nil
    }
}

/// 本地漫画章节索引记录
public struct LocalChapterRecord: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let number: Double
    public let zipEntries: [LocalZipImageEntry]
    public let pdfPageCount: Int

    public init(
        id: String,
        title: String,
        number: Double,
        zipEntries: [LocalZipImageEntry] = [],
        pdfPageCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.number = number
        self.zipEntries = zipEntries
        self.pdfPageCount = pdfPageCount
    }
}

/// 本地漫画合集中的单册（单卷文件）记录
public struct LocalVolumeRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var customLabel: String?
    public let format: LocalMangaFormat
    public let archiveFileName: String
    public let fileSizeBytes: Int64
    public let pageCount: Int
    public let chapters: [LocalChapterRecord]
    public let addedAt: Date

    public init(
        id: String,
        title: String,
        customLabel: String? = nil,
        format: LocalMangaFormat,
        archiveFileName: String,
        fileSizeBytes: Int64,
        pageCount: Int,
        chapters: [LocalChapterRecord],
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.customLabel = customLabel
        self.format = format
        self.archiveFileName = archiveFileName
        self.fileSizeBytes = fileSizeBytes
        self.pageCount = pageCount
        self.chapters = chapters
        self.addedAt = addedAt
    }

    public var coverURLString: String {
        LocalMangaLibraryManager.coverURLString(for: id)
    }

    public var chapterIDs: [String] {
        if chapters.isEmpty {
            return ["\(id)::vol0"]
        }
        return chapters.map(\.id)
    }
}

/// 本地单行本分册卷号提取与命名工具
public enum LocalVolumeNaming {
    private static let explicitCjkPattern = try! NSRegularExpression(
        pattern: #"第\s*(\d+(?:\.\d+)?)\s*([卷册冊集部篇话話回])"#,
        options: []
    )

    private static let prefixUnitPattern = try! NSRegularExpression(
        pattern: #"([卷册冊集])\s*(\d+(?:\.\d+)?)"#,
        options: []
    )

    private static let englishVolPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:\bvol\.?|\bvolume|\bv)\s*(\d+(?:\.\d+)?)"#,
        options: []
    )

    private static let specialLabelPattern = try! NSRegularExpression(
        pattern: #"(?:上|中|下|前|后|番外|外传|外傳|特别|特別|公式|特典)[卷册冊篇本集]?"#,
        options: []
    )

    private static let trailingNumberPattern = try! NSRegularExpression(
        pattern: #"(?:[-—_·\s]|\[|\(|（)(\d{1,3}(?:\.\d+)?)(?:\]|\)|）)?\s*$"#,
        options: []
    )

    private static let stripTrailingVolumeRegex = try! NSRegularExpression(
        pattern: #"\s*(?:[-—_·~～]+\s*)?(?:\[|\(|（|【)?\s*(?:第\s*\d+(?:\.\d+)?\s*[卷册冊集部篇话話]|(?:卷|册|冊|集|(?i:vol\.?|volume))\s*\d+(?:\.\d+)?|(?:上|中|下)[卷册冊])\s*(?:\]|\)|）|】)?\s*$"#,
        options: []
    )

    /// 提取用于分册自动排序的卷序号
    public static func extractVolumeNumber(from title: String) -> Double? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        for regex in [explicitCjkPattern, englishVolPattern] {
            if let m = regex.firstMatch(in: trimmed, options: [], range: nsRange),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: trimmed),
               let val = Double(trimmed[r]) {
                return val
            }
        }

        if let m = prefixUnitPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 3,
           let r = Range(m.range(at: 2), in: trimmed),
           let val = Double(trimmed[r]) {
            return val
        }

        if let m = trailingNumberPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 2,
           let r = Range(m.range(at: 1), in: trimmed),
           let val = Double(trimmed[r]) {
            return val
        }

        return nil
    }

    /// 生成分册画廊卡片上的精简卷标（如「第 1 卷」「第 4 卷」「番外篇」）
    public static func shortDisplayLabel(for volume: LocalVolumeRecord, index: Int) -> String {
        if let custom = volume.customLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }

        let trimmed = volume.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        if let m = explicitCjkPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 3,
           let numRange = Range(m.range(at: 1), in: trimmed),
           let unitRange = Range(m.range(at: 2), in: trimmed) {
            let numText = cleanNumberString(String(trimmed[numRange]))
            let rawUnit = String(trimmed[unitRange])
            let normalizedUnit = rawUnit == "冊" ? "册" : (rawUnit == "話" ? "话" : rawUnit)
            return "第 \(numText) \(normalizedUnit)"
        }

        if let m = prefixUnitPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 3,
           let unitRange = Range(m.range(at: 1), in: trimmed),
           let numRange = Range(m.range(at: 2), in: trimmed) {
            let rawUnit = String(trimmed[unitRange])
            let normalizedUnit = rawUnit == "冊" ? "册" : rawUnit
            let numText = cleanNumberString(String(trimmed[numRange]))
            return "第 \(numText) \(normalizedUnit)"
        }

        if let m = englishVolPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 2,
           let numRange = Range(m.range(at: 1), in: trimmed) {
            let numText = cleanNumberString(String(trimmed[numRange]))
            return "第 \(numText) 卷"
        }

        if let m = specialLabelPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           let r = Range(m.range(at: 0), in: trimmed) {
            let text = String(trimmed[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return text
            }
        }

        if let m = trailingNumberPattern.firstMatch(in: trimmed, options: [], range: nsRange),
           m.numberOfRanges >= 2,
           let numRange = Range(m.range(at: 1), in: trimmed) {
            let numText = cleanNumberString(String(trimmed[numRange]))
            return "第 \(numText) 卷"
        }

        return "第 \(index + 1) 卷"
    }

    /// 剥离标题末尾的单卷尾缀（如「孤高之人 - 卷 04」 -> 「孤高之人」）
    public static func stripTrailingVolumeSuffix(from title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let stripped = stripTrailingVolumeRegex.stringByReplacingMatches(
            in: trimmed,
            options: [],
            range: nsRange,
            withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        guard !stripped.isEmpty, stripped != trimmed, stripped.count >= 2 else {
            return nil
        }
        return stripped
    }

    private static func cleanNumberString(_ raw: String) -> String {
        if let intVal = Int(raw) {
            return "\(intVal)"
        }
        if let dblVal = Double(raw) {
            if dblVal.rounded() == dblVal {
                return "\(Int(dblVal))"
            }
            return String(format: "%g", dblVal)
        }
        return raw
    }
}

/// 已导入本地漫画库的持久化元数据（支持单册与多册合集）
public struct LocalMangaRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var author: String?
    public var format: LocalMangaFormat
    public var archiveFileName: String
    public var fileSizeBytes: Int64
    public var pageCount: Int
    public var chapters: [LocalChapterRecord]
    public let importedAt: Date
    public var volumes: [LocalVolumeRecord]
    public var coverVolumeID: String?
    public var hasCustomSeriesTitle: Bool
    public var hasCustomCover: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case author
        case format
        case archiveFileName
        case fileSizeBytes
        case pageCount
        case chapters
        case importedAt
        case volumes
        case coverVolumeID
        case hasCustomSeriesTitle
        case hasCustomCover
    }

    public init(
        id: String,
        title: String,
        author: String?,
        format: LocalMangaFormat,
        archiveFileName: String,
        fileSizeBytes: Int64,
        pageCount: Int,
        chapters: [LocalChapterRecord],
        importedAt: Date,
        volumes: [LocalVolumeRecord]? = nil,
        coverVolumeID: String? = nil,
        hasCustomSeriesTitle: Bool = false,
        hasCustomCover: Bool = false
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.format = format
        self.archiveFileName = archiveFileName
        self.fileSizeBytes = fileSizeBytes
        self.pageCount = pageCount
        self.chapters = chapters
        self.importedAt = importedAt
        if let volumes, !volumes.isEmpty {
            self.volumes = volumes
        } else {
            self.volumes = [
                LocalVolumeRecord(
                    id: id,
                    title: title,
                    format: format,
                    archiveFileName: archiveFileName,
                    fileSizeBytes: fileSizeBytes,
                    pageCount: pageCount,
                    chapters: chapters,
                    addedAt: importedAt
                )
            ]
        }
        self.coverVolumeID = coverVolumeID
        self.hasCustomSeriesTitle = hasCustomSeriesTitle
        self.hasCustomCover = hasCustomCover
        recalculateAggregates()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let title = try container.decode(String.self, forKey: .title)
        let author = try container.decodeIfPresent(String.self, forKey: .author)
        let format = try container.decode(LocalMangaFormat.self, forKey: .format)
        let archiveFileName = try container.decode(String.self, forKey: .archiveFileName)
        let fileSizeBytes = try container.decode(Int64.self, forKey: .fileSizeBytes)
        let pageCount = try container.decode(Int.self, forKey: .pageCount)
        let chapters = (try? container.decode([LocalChapterRecord].self, forKey: .chapters)) ?? []
        let importedAt = (try? container.decode(Date.self, forKey: .importedAt)) ?? Date()
        let decodedVolumes = try? container.decode([LocalVolumeRecord].self, forKey: .volumes)
        let coverVolumeID = try container.decodeIfPresent(String.self, forKey: .coverVolumeID)
        let hasCustomSeriesTitle = (try? container.decode(Bool.self, forKey: .hasCustomSeriesTitle)) ?? false
        let hasCustomCover = (try? container.decode(Bool.self, forKey: .hasCustomCover)) ?? false

        self.init(
            id: id,
            title: title,
            author: author,
            format: format,
            archiveFileName: archiveFileName,
            fileSizeBytes: fileSizeBytes,
            pageCount: pageCount,
            chapters: chapters,
            importedAt: importedAt,
            volumes: decodedVolumes,
            coverVolumeID: coverVolumeID,
            hasCustomSeriesTitle: hasCustomSeriesTitle,
            hasCustomCover: hasCustomCover
        )
    }

    public var resolvedVolumes: [LocalVolumeRecord] {
        if !volumes.isEmpty {
            return volumes
        }
        return [
            LocalVolumeRecord(
                id: id,
                title: title,
                format: format,
                archiveFileName: archiveFileName,
                fileSizeBytes: fileSizeBytes,
                pageCount: pageCount,
                chapters: chapters,
                addedAt: importedAt
            )
        ]
    }

    public var volumeCount: Int {
        max(resolvedVolumes.count, 1)
    }

    public var chapterCount: Int {
        max(buildReaderChapters().count, 1)
    }

    public var resolvedCoverVolumeID: String {
        let vols = resolvedVolumes
        if let coverVolumeID, vols.contains(where: { $0.id == coverVolumeID }) {
            return coverVolumeID
        }
        return vols.first?.id ?? id
    }

    public mutating func recalculateAggregates() {
        let vols = resolvedVolumes
        self.volumes = vols
        self.fileSizeBytes = vols.reduce(0) { $0 + $1.fileSizeBytes }
        self.pageCount = vols.reduce(0) { $0 + $1.pageCount }
        if let first = vols.first {
            self.format = first.format
            self.archiveFileName = first.archiveFileName
            self.chapters = first.chapters
        }
        if let coverVolumeID, !vols.contains(where: { $0.id == coverVolumeID }) {
            self.coverVolumeID = vols.first?.id
            self.hasCustomCover = false
        }
    }

    /// 构建供阅读器连续跨卷阅读的章节序列（保持首册原始 chapterID 兼容历史阅读进度）
    public func buildReaderChapters() -> [MangaChapter] {
        let vols = resolvedVolumes
        let isMultiVolume = vols.count > 1
        var result: [MangaChapter] = []

        for (vIdx, vol) in vols.enumerated() {
            let shortLabel = LocalVolumeNaming.shortDisplayLabel(for: vol, index: vIdx)
            if vol.chapters.count <= 1 {
                let chID = vol.chapters.first?.id ?? "\(vol.id)::vol0"
                let displayTitle: String
                if isMultiVolume {
                    displayTitle = shortLabel
                } else {
                    displayTitle = shortLabel
                }
                result.append(
                    MangaChapter(
                        id: chID,
                        mangaID: id,
                        title: displayTitle,
                        number: Double(result.count + 1)
                    )
                )
            } else {
                for ch in vol.chapters {
                    let displayTitle = isMultiVolume ? "\(shortLabel) · \(ch.title)" : ch.title
                    result.append(
                        MangaChapter(
                            id: ch.id,
                            mangaID: id,
                            title: displayTitle,
                            number: Double(result.count + 1)
                        )
                    )
                }
            }
        }
        return result
    }

    public func toManga() -> Manga {
        let vols = resolvedVolumes
        let formattedSize = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
        let resolvedAuthor: String
        if let author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedAuthor = author
        } else {
            resolvedAuthor = "本地导入"
        }

        var distinctFormats: [String] = []
        for v in vols {
            let tag = v.format.displayTag
            if !distinctFormats.contains(tag) {
                distinctFormats.append(tag)
            }
        }
        var tags = ["本地"]
        tags.append(contentsOf: distinctFormats)

        let formatSummaryText = distinctFormats.count == 1 ? distinctFormats[0] : "多格式"
        let summaryText: String
        if vols.count > 1 {
            summaryText = "本地 \(formatSummaryText) 合集 · 共 \(vols.count) 册 · \(pageCount) 页（\(formattedSize)）"
        } else {
            summaryText = "本地 \(formatSummaryText) 漫画 · 共 1 册 · \(pageCount) 页（\(formattedSize)）"
        }

        return Manga(
            id: id,
            sourceID: LocalMangaSource.sourceID,
            title: title,
            author: resolvedAuthor,
            coverURL: LocalMangaLibraryManager.coverURLString(for: resolvedCoverVolumeID),
            coverHeaders: [:],
            summary: summaryText,
            tags: tags,
            statusText: vols.count > 1 ? "共 \(vols.count) 册" : "共 1 册"
        )
    }
}

/// 本地漫画库持久化管理器（CBZ / ZIP / PDF / EPUB 导入、多册合集管理、封面提取与按需图像渲染）
@MainActor
public final class LocalMangaLibraryManager: ObservableObject {
    public static let shared = LocalMangaLibraryManager()

    /// 支持导入的 UniformTypeIdentifier 列表（兼容 CBZ / ZIP / PDF / EPUB 及被识别为通用 data 的文件）
    public nonisolated static var supportedImportContentTypes: [UTType] {
        var types: [UTType] = []
        let candidates: [UTType?] = [
            UTType("org.comicbook.cbz-archive"),
            UTType("com.macitbetter.cbz-archive"),
            UTType(filenameExtension: "cbz"),
            UTType("org.idpf.epub-container"),
            UTType(filenameExtension: "epub"),
            .zip,
            .pdf,
            .archive,
            .data,
        ]
        for candidate in candidates {
            if let t = candidate, !types.contains(t) {
                types.append(t)
            }
        }
        return types
    }

    @Published public private(set) var records: [LocalMangaRecord] = []
    @Published public private(set) var isImporting = false

    private let baseDirectory: URL
    private let archivesDirectory: URL
    private let coversDirectory: URL
    private let indexFileURL: URL

    /// 线程安全只读快照盒，供 OnlineImageLoader 后台线程按需解图使用
    private nonisolated let snapshotBox = LocalRecordCacheBox()

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())

        var base = appSupport.appendingPathComponent("LocalMangaLibrary", isDirectory: true)
        let archives = base.appendingPathComponent("Archives", isDirectory: true)
        let covers = base.appendingPathComponent("Covers", isDirectory: true)

        try? FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: covers, withIntermediateDirectories: true)

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? base.setResourceValues(values)

        self.baseDirectory = base
        self.archivesDirectory = archives
        self.coversDirectory = covers
        self.indexFileURL = base.appendingPathComponent("index.json")

        loadIndex()
    }

    // MARK: - Virtual URL Scheme Builders

    public nonisolated static func coverURLString(for targetID: String) -> String {
        "localmanga://cover/\(targetID)"
    }

    public nonisolated static func zipPageURLString(mangaID: String, chapterIndex: Int, pageIndex: Int) -> String {
        "localmanga://zip/\(mangaID)/\(chapterIndex)/\(pageIndex)"
    }

    public nonisolated static func pdfPageURLString(mangaID: String, pageIndex: Int) -> String {
        "localmanga://pdf/\(mangaID)/\(pageIndex)"
    }

    public nonisolated static func volumeZipPageURLString(
        mangaID: String,
        volumeID: String,
        chapterIndex: Int,
        pageIndex: Int
    ) -> String {
        "localmanga://volzip/\(mangaID)/\(volumeID)/\(chapterIndex)/\(pageIndex)"
    }

    public nonisolated static func volumePdfPageURLString(
        mangaID: String,
        volumeID: String,
        pageIndex: Int
    ) -> String {
        "localmanga://volpdf/\(mangaID)/\(volumeID)/\(pageIndex)"
    }

    // MARK: - Query APIs

    public nonisolated func recordSnapshot(for mangaID: String) -> LocalMangaRecord? {
        snapshotBox.record(for: mangaID)
    }

    public nonisolated func allRecordSnapshots() -> [LocalMangaRecord] {
        snapshotBox.allRecords()
    }

    public func record(for mangaID: String) -> LocalMangaRecord? {
        records.first(where: { $0.id == mangaID })
    }

    public func totalDiskSizeBytes() -> Int64 {
        records.reduce(0) { $0 + $1.fileSizeBytes }
    }

    /// 供局域网传书服务定位封面缩略图物理文件或按需渲染 JPEG 数据（线程安全）
    public nonisolated func coverJPEGData(for targetID: String) -> Data? {
        let cleanID = (targetID as NSString).lastPathComponent
        guard !cleanID.isEmpty, cleanID != ".", cleanID != ".." else { return nil }
        let fileURL = coversDirectory.appendingPathComponent("\(cleanID).jpg")
        if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
            return data
        }
        #if canImport(UIKit)
        if let fallback = renderFallbackCover(targetID: cleanID) {
            return fallback.jpegData(compressionQuality: 0.82)
        }
        #endif
        return nil
    }

    /// 供局域网传书服务安全定位已导入分册的物理归档文件 URL（防止目录穿越）
    public nonisolated func resolvedArchiveFileURL(for archiveFileName: String) -> URL? {
        let cleanName = (archiveFileName as NSString).lastPathComponent
        guard !cleanName.isEmpty, cleanName == archiveFileName, cleanName != ".", cleanName != ".." else {
            return nil
        }
        let url = archivesDirectory.appendingPathComponent(cleanName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    // MARK: - Import & Collection Management

    /// 批量导入本地 CBZ / ZIP / PDF / EPUB 文件为独立漫画条目
    public func importFiles(from urls: [URL]) async -> (imported: [Manga], failedNames: [String]) {
        guard !urls.isEmpty else { return ([], []) }
        isImporting = true
        defer { isImporting = false }

        let archivesDir = self.archivesDirectory
        let coversDir = self.coversDirectory

        let results: [(LocalMangaRecord?, String?)] = await Task.detached(priority: .userInitiated) {
            var output: [(LocalMangaRecord?, String?)] = []
            for sourceURL in urls {
                let accessed = sourceURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        sourceURL.stopAccessingSecurityScopedResource()
                    }
                }
                let fileName = sourceURL.lastPathComponent
                do {
                    let record = try Self.importSingleFileSync(
                        sourceURL: sourceURL,
                        archivesDir: archivesDir,
                        coversDir: coversDir
                    )
                    output.append((record, nil))
                } catch {
                    let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    let display = reason.isEmpty ? fileName : "\(fileName)（\(reason)）"
                    output.append((nil, display))
                }
            }
            return output
        }.value

        var importedMangas: [Manga] = []
        var failedNames: [String] = []

        for (record, failed) in results {
            if let record {
                records.insert(record, at: 0)
                importedMangas.append(record.toManga())
            } else if let failed {
                failedNames.append(failed)
            }
        }

        if !importedMangas.isEmpty {
            syncSnapshot()
            saveIndex()
        }

        return (importedMangas, failedNames)
    }

    /// 直接从系统文件导入新分册并追加到指定本地漫画合集（不产生多余散落书架条目）
    public func appendFilesToCollection(
        recordID: String,
        from urls: [URL]
    ) async -> (addedCount: Int, failedNames: [String]) {
        guard !urls.isEmpty, records.contains(where: { $0.id == recordID }) else {
            return (0, [])
        }
        isImporting = true
        defer { isImporting = false }

        let archivesDir = self.archivesDirectory
        let coversDir = self.coversDirectory

        let results: [(LocalMangaRecord?, String?)] = await Task.detached(priority: .userInitiated) {
            var output: [(LocalMangaRecord?, String?)] = []
            for sourceURL in urls {
                let accessed = sourceURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        sourceURL.stopAccessingSecurityScopedResource()
                    }
                }
                let fileName = sourceURL.lastPathComponent
                do {
                    let parsedRecord = try Self.importSingleFileSync(
                        sourceURL: sourceURL,
                        archivesDir: archivesDir,
                        coversDir: coversDir
                    )
                    output.append((parsedRecord, nil))
                } catch {
                    let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    let display = reason.isEmpty ? fileName : "\(fileName)（\(reason)）"
                    output.append((nil, display))
                }
            }
            return output
        }.value

        guard let targetIdx = records.firstIndex(where: { $0.id == recordID }) else {
            // 若等待导入期间原合集被删除，将刚导入的文件降级保存为独立记录避免孤儿文件
            for (rec, _) in results {
                if let rec { records.insert(rec, at: 0) }
            }
            syncSnapshot()
            saveIndex()
            return (0, results.compactMap(\.1))
        }

        var newVolumes: [LocalVolumeRecord] = []
        var failedNames: [String] = []
        var candidateAuthor: String?

        for (parsedRecord, failed) in results {
            if let parsedRecord {
                newVolumes.append(contentsOf: parsedRecord.resolvedVolumes)
                if candidateAuthor == nil,
                   let a = parsedRecord.author?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !a.isEmpty {
                    candidateAuthor = a
                }
            } else if let failed {
                failedNames.append(failed)
            }
        }

        guard !newVolumes.isEmpty else {
            return (0, failedNames)
        }

        var updated = records[targetIdx]
        let wasSingleVolume = updated.resolvedVolumes.count == 1
        var combined = updated.resolvedVolumes
        combined.append(contentsOf: newVolumes)
        combined = Self.sortVolumesNaturally(combined)

        if (updated.author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           let candidateAuthor {
            updated.author = candidateAuthor
        }

        // 首次从单册扩展为多册合集时：自动剥离原单卷尾缀（如「孤高之人 - 卷 04」 -> 「孤高之人」）并默认取首卷封面
        if wasSingleVolume && combined.count > 1 {
            if !updated.hasCustomSeriesTitle,
               let cleanSeriesTitle = LocalVolumeNaming.stripTrailingVolumeSuffix(from: updated.title) {
                updated.title = cleanSeriesTitle
            }
            if !updated.hasCustomCover {
                updated.coverVolumeID = combined.first?.id
            }
        }

        updated.volumes = combined
        updated.recalculateAggregates()
        records[targetIdx] = updated

        syncSnapshot()
        saveIndex()
        return (newVolumes.count, failedNames)
    }

    /// 将本地库中已导入的其他漫画合并入目标合集（零文件拷贝，秒级完成）
    public func mergeRecordsIntoCollection(
        targetID: String,
        sourceIDs: [String]
    ) -> Int {
        let validSourceIDs = Set(sourceIDs).subtracting([targetID])
        guard !validSourceIDs.isEmpty,
              let targetIdx = records.firstIndex(where: { $0.id == targetID }) else {
            return 0
        }

        let sourceRecords = records.filter { validSourceIDs.contains($0.id) }
        guard !sourceRecords.isEmpty else { return 0 }

        var updated = records[targetIdx]
        let wasSingleVolume = updated.resolvedVolumes.count == 1
        var combined = updated.resolvedVolumes
        var addedVolumeCount = 0

        for src in sourceRecords {
            for vol in src.resolvedVolumes where !combined.contains(where: { $0.id == vol.id }) {
                combined.append(vol)
                addedVolumeCount += 1
            }
            if (updated.author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
               let srcAuthor = src.author?.trimmingCharacters(in: .whitespacesAndNewlines),
               !srcAuthor.isEmpty {
                updated.author = srcAuthor
            }
        }

        guard addedVolumeCount > 0 else { return 0 }

        combined = Self.sortVolumesNaturally(combined)
        if wasSingleVolume && combined.count > 1 {
            if !updated.hasCustomSeriesTitle,
               let cleanSeriesTitle = LocalVolumeNaming.stripTrailingVolumeSuffix(from: updated.title) {
                updated.title = cleanSeriesTitle
            }
            if !updated.hasCustomCover {
                updated.coverVolumeID = combined.first?.id
            }
        }

        updated.volumes = combined
        updated.recalculateAggregates()
        records[targetIdx] = updated

        // 仅移除源记录索引（物理归档文件与封面现已归属目标合集，不删除磁盘文件）
        records.removeAll { validSourceIDs.contains($0.id) }

        syncSnapshot()
        saveIndex()
        return addedVolumeCount
    }

    /// 修改分册自定义显示名称（传空字符串恢复自动卷号识别）
    public func renameVolume(in recordID: String, volumeID: String, customLabel: String?) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return }
        var updated = records[rIdx]
        var vols = updated.resolvedVolumes
        guard let vIdx = vols.firstIndex(where: { $0.id == volumeID }) else { return }

        let trimmed = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        vols[vIdx].customLabel = (trimmed?.isEmpty == false) ? trimmed : nil
        updated.volumes = vols
        updated.recalculateAggregates()
        records[rIdx] = updated
        syncSnapshot()
        saveIndex()
    }

    /// 修改合集主标题
    public func renameCollection(recordID: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return }
        var updated = records[rIdx]
        updated.title = trimmed
        updated.hasCustomSeriesTitle = true
        records[rIdx] = updated
        syncSnapshot()
        saveIndex()
    }

    /// 将指定分册的封面设为整个合集的主封面
    public func setCollectionCover(recordID: String, volumeID: String) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return }
        var updated = records[rIdx]
        guard updated.resolvedVolumes.contains(where: { $0.id == volumeID }) else { return }
        updated.coverVolumeID = volumeID
        updated.hasCustomCover = true
        records[rIdx] = updated
        syncSnapshot()
        saveIndex()
    }

    /// 调整合集内分册顺序（offset 为 -1 前移，+1 后移）
    public func moveVolume(in recordID: String, volumeID: String, offset: Int) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return }
        var updated = records[rIdx]
        var vols = updated.resolvedVolumes
        guard let vIdx = vols.firstIndex(where: { $0.id == volumeID }) else { return }
        let destIdx = vIdx + offset
        guard vols.indices.contains(destIdx) else { return }

        let item = vols.remove(at: vIdx)
        vols.insert(item, at: destIdx)
        updated.volumes = vols
        updated.recalculateAggregates()
        records[rIdx] = updated
        syncSnapshot()
        saveIndex()
    }

    /// 按标题中的卷号对合集分册执行一键智能重排
    public func sortCollectionVolumesNaturally(recordID: String) {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return }
        var updated = records[rIdx]
        updated.volumes = Self.sortVolumesNaturally(updated.resolvedVolumes)
        if !updated.hasCustomCover {
            updated.coverVolumeID = updated.volumes.first?.id
        }
        updated.recalculateAggregates()
        records[rIdx] = updated
        syncSnapshot()
        saveIndex()
    }

    /// 将合集中的某一册拆分为独立的本地漫画条目（不删除物理文件）
    public func splitVolumeAsStandalone(from recordID: String, volumeID: String) -> Manga? {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return nil }
        var updated = records[rIdx]
        var vols = updated.resolvedVolumes
        guard vols.count > 1,
              let vIdx = vols.firstIndex(where: { $0.id == volumeID }) else {
            return nil
        }

        let removedVol = vols.remove(at: vIdx)
        updated.volumes = vols
        updated.recalculateAggregates()
        records[rIdx] = updated

        let standaloneID = removedVol.id == recordID ? UUID().uuidString.lowercased() : removedVol.id
        // 若被拆出的是原本与合集同 ID 的首册，复制一份独立封面缩略图给新条目，防止封面冲突
        if standaloneID != removedVol.id {
            let srcCover = coversDirectory.appendingPathComponent("\(removedVol.id).jpg")
            let dstCover = coversDirectory.appendingPathComponent("\(standaloneID).jpg")
            try? FileManager.default.copyItem(at: srcCover, to: dstCover)
        }

        let standaloneVolume = LocalVolumeRecord(
            id: standaloneID,
            title: removedVol.title,
            customLabel: nil,
            format: removedVol.format,
            archiveFileName: removedVol.archiveFileName,
            fileSizeBytes: removedVol.fileSizeBytes,
            pageCount: removedVol.pageCount,
            chapters: removedVol.chapters,
            addedAt: Date()
        )
        let standaloneRecord = LocalMangaRecord(
            id: standaloneID,
            title: removedVol.title,
            author: updated.author,
            format: removedVol.format,
            archiveFileName: removedVol.archiveFileName,
            fileSizeBytes: removedVol.fileSizeBytes,
            pageCount: removedVol.pageCount,
            chapters: removedVol.chapters,
            importedAt: Date(),
            volumes: [standaloneVolume]
        )
        records.insert(standaloneRecord, at: 0)

        syncSnapshot()
        saveIndex()
        return standaloneRecord.toManga()
    }

    /// 从合集中彻底删除某一册及其物理文件（仅当合集至少有 2 册时允许单册删除）
    public func deleteVolumeFromCollection(recordID: String, volumeID: String) -> Bool {
        guard let rIdx = records.firstIndex(where: { $0.id == recordID }) else { return false }
        var updated = records[rIdx]
        var vols = updated.resolvedVolumes
        guard vols.count > 1,
              let vIdx = vols.firstIndex(where: { $0.id == volumeID }) else {
            return false
        }

        let removed = vols.remove(at: vIdx)
        let archiveURL = archivesDirectory.appendingPathComponent(removed.archiveFileName)
        let coverURL = coversDirectory.appendingPathComponent("\(removed.id).jpg")
        try? FileManager.default.removeItem(at: archiveURL)
        if removed.id != recordID || !vols.contains(where: { $0.id == recordID }) {
            try? FileManager.default.removeItem(at: coverURL)
        }

        updated.volumes = vols
        updated.recalculateAggregates()
        records[rIdx] = updated

        syncSnapshot()
        saveIndex()
        return true
    }

    /// 彻底删除整个本地漫画条目（含合集内全部分册源文件与封面）
    public func deleteRecord(id: String) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let target = records.remove(at: idx)
        removeAllFiles(for: target)
        syncSnapshot()
        saveIndex()
    }

    /// 清空全部本地漫画源文件
    public func deleteAllRecords() {
        for record in records {
            removeAllFiles(for: record)
        }
        records.removeAll()
        syncSnapshot()
        saveIndex()
    }

    private func removeAllFiles(for record: LocalMangaRecord) {
        for vol in record.resolvedVolumes {
            let archiveURL = archivesDirectory.appendingPathComponent(vol.archiveFileName)
            let coverURL = coversDirectory.appendingPathComponent("\(vol.id).jpg")
            try? FileManager.default.removeItem(at: archiveURL)
            try? FileManager.default.removeItem(at: coverURL)
        }
        let legacyArchiveURL = archivesDirectory.appendingPathComponent(record.archiveFileName)
        let legacyCoverURL = coversDirectory.appendingPathComponent("\(record.id).jpg")
        try? FileManager.default.removeItem(at: legacyArchiveURL)
        try? FileManager.default.removeItem(at: legacyCoverURL)
    }

    private nonisolated static func sortVolumesNaturally(_ volumes: [LocalVolumeRecord]) -> [LocalVolumeRecord] {
        guard volumes.count > 1 else { return volumes }
        let indexed = volumes.enumerated().map { (idx, vol) in
            (idx: idx, vol: vol, num: LocalVolumeNaming.extractVolumeNumber(from: vol.title))
        }
        let detectedCount = indexed.filter { $0.num != nil }.count
        // 若至少有一半分册能识别到明确卷号，优先按卷号升序排列；否则按标题自然序排列
        if detectedCount * 2 >= volumes.count {
            return indexed.sorted { lhs, rhs in
                switch (lhs.num, rhs.num) {
                case let (l?, r?):
                    if l != r { return l < r }
                    return lhs.idx < rhs.idx
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    let cmp = lhs.vol.title.localizedStandardCompare(rhs.vol.title)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    return lhs.idx < rhs.idx
                }
            }.map(\.vol)
        } else {
            return volumes.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
        }
    }

    // MARK: - On-Demand Image Rendering (Thread-Safe, Nonisolated)

    /// 提取本地 CBZ / ZIP 页面未解码的原始图片字节流（供 PC 显卡远程超分等零转码直传）
    public nonisolated func extractRawImageData(for urlString: String) -> Data? {
        guard urlString.hasPrefix("localmanga://") else { return nil }
        let stripped = String(urlString.dropFirst("localmanga://".count))
        let parts = stripped.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }

        switch parts[0] {
        case "volzip":
            guard parts.count >= 5,
                  let chIdx = Int(parts[3]),
                  let pgIdx = Int(parts[4]),
                  let record = recordSnapshot(for: parts[1]),
                  let vol = record.resolvedVolumes.first(where: { $0.id == parts[2] }),
                  vol.chapters.indices.contains(chIdx),
                  vol.chapters[chIdx].zipEntries.indices.contains(pgIdx) else {
                return nil
            }
            let entry = vol.chapters[chIdx].zipEntries[pgIdx]
            let archiveURL = archivesDirectory.appendingPathComponent(vol.archiveFileName)
            return try? LocalZipArchiveReader.extractData(at: archiveURL, entry: entry)

        case "zip":
            let mangaID = parts[1]
            guard parts.count >= 4,
                  let chIdx = Int(parts[2]),
                  let pgIdx = Int(parts[3]),
                  let record = recordSnapshot(for: mangaID),
                  let firstVol = record.resolvedVolumes.first,
                  firstVol.chapters.indices.contains(chIdx),
                  firstVol.chapters[chIdx].zipEntries.indices.contains(pgIdx) else {
                return nil
            }
            let entry = firstVol.chapters[chIdx].zipEntries[pgIdx]
            let archiveURL = archivesDirectory.appendingPathComponent(firstVol.archiveFileName)
            return try? LocalZipArchiveReader.extractData(at: archiveURL, entry: entry)

        default:
            return nil
        }
    }

    /// 探测本地漫画页面真实像素/页面尺寸（CBZ/ZIP 仅读图片文件头，PDF 读 MediaBox，零位图解码开销）
    public nonisolated func probeImageSize(for urlString: String) -> CGSize? {
        guard urlString.hasPrefix("localmanga://") else { return nil }
        let stripped = String(urlString.dropFirst("localmanga://".count))
        let parts = stripped.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }

        switch parts[0] {
        case "volzip", "zip":
            guard let data = extractRawImageData(for: urlString) else { return nil }
            return OnlineImageLoader.probeImageHeaderSize(from: data)

        case "volpdf":
            guard parts.count >= 4,
                  let pgIdx = Int(parts[3]),
                  let record = recordSnapshot(for: parts[1]),
                  let vol = record.resolvedVolumes.first(where: { $0.id == parts[2] }) else {
                return nil
            }
            let archiveURL = archivesDirectory.appendingPathComponent(vol.archiveFileName)
            return LocalPDFArchiveReader.pageSize(at: archiveURL, pageIndex: pgIdx)

        case "pdf":
            let mangaID = parts[1]
            guard parts.count >= 3,
                  let pgIdx = Int(parts[2]),
                  let record = recordSnapshot(for: mangaID),
                  let firstVol = record.resolvedVolumes.first else {
                return nil
            }
            let archiveURL = archivesDirectory.appendingPathComponent(firstVol.archiveFileName)
            return LocalPDFArchiveReader.pageSize(at: archiveURL, pageIndex: pgIdx)

        default:
            return nil
        }
    }

    #if canImport(UIKit)
    public nonisolated func renderImage(for urlString: String) -> UIImage? {
        guard urlString.hasPrefix("localmanga://") else { return nil }
        let stripped = String(urlString.dropFirst("localmanga://".count))
        let parts = stripped.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }

        let kind = parts[0]

        switch kind {
        case "cover":
            let targetID = parts[1]
            let coverURL = coversDirectory.appendingPathComponent("\(targetID).jpg")
            if let data = try? Data(contentsOf: coverURL), let img = UIImage(data: data) {
                return img
            }
            return renderFallbackCover(targetID: targetID)

        case "volzip", "zip":
            guard let data = extractRawImageData(for: urlString) else {
                return nil
            }
            return UIImage(data: data)

        case "volpdf":
            guard parts.count >= 4,
                  let pgIdx = Int(parts[3]),
                  let record = recordSnapshot(for: parts[1]),
                  let vol = record.resolvedVolumes.first(where: { $0.id == parts[2] }) else {
                return nil
            }
            let archiveURL = archivesDirectory.appendingPathComponent(vol.archiveFileName)
            return LocalPDFArchiveReader.renderPage(at: archiveURL, pageIndex: pgIdx, targetLongEdge: 2200)

        case "pdf":
            let mangaID = parts[1]
            guard parts.count >= 3,
                  let pgIdx = Int(parts[2]),
                  let record = recordSnapshot(for: mangaID),
                  let firstVol = record.resolvedVolumes.first else {
                return nil
            }
            let archiveURL = archivesDirectory.appendingPathComponent(firstVol.archiveFileName)
            return LocalPDFArchiveReader.renderPage(at: archiveURL, pageIndex: pgIdx, targetLongEdge: 2200)

        default:
            return nil
        }
    }

    private nonisolated func renderFallbackCover(targetID: String) -> UIImage? {
        if let record = recordSnapshot(for: targetID),
           let vol = record.resolvedVolumes.first {
            return renderVolumeCover(vol)
        }
        for record in allRecordSnapshots() {
            if let vol = record.resolvedVolumes.first(where: { $0.id == targetID }) {
                return renderVolumeCover(vol)
            }
        }
        return nil
    }

    private nonisolated func renderVolumeCover(_ vol: LocalVolumeRecord) -> UIImage? {
        let archiveURL = archivesDirectory.appendingPathComponent(vol.archiveFileName)
        switch vol.format {
        case .cbz, .zip, .epub:
            guard let firstEntry = vol.chapters.first?.zipEntries.first,
                  let data = try? LocalZipArchiveReader.extractData(at: archiveURL, entry: firstEntry) else {
                return nil
            }
            return UIImage(data: data)
        case .pdf:
            return LocalPDFArchiveReader.renderPage(at: archiveURL, pageIndex: 0, targetLongEdge: 900)
        }
    }
    #endif

    // MARK: - Internal Import Worker

    private nonisolated static func importSingleFileSync(
        sourceURL: URL,
        archivesDir: URL,
        coversDir: URL
    ) throws -> LocalMangaRecord {
        let id = UUID().uuidString.lowercased()
        let rawTitle = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var title = rawTitle.isEmpty ? "本地漫画" : rawTitle
        var author: String? = nil

        let fm = FileManager.default
        if !fm.fileExists(atPath: archivesDir.path) {
            try fm.createDirectory(at: archivesDir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: coversDir.path) {
            try fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        }

        // 先通过 NSFileCoordinator 安全读取/拷贝到沙盒临时文件，再按扩展名+魔数判断格式
        let tempCopyURL = archivesDir.appendingPathComponent("tmp_\(id).\(sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension.lowercased())")
        if fm.fileExists(atPath: tempCopyURL.path) {
            try? fm.removeItem(at: tempCopyURL)
        }

        var coordinatorError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: sourceURL, options: [.withoutChanges], error: &coordinatorError) { readableURL in
            do {
                try fm.copyItem(at: readableURL, to: tempCopyURL)
            } catch {
                copyError = error
            }
        }
        if let copyError {
            throw copyError
        }
        if let coordinatorError, !fm.fileExists(atPath: tempCopyURL.path) {
            throw coordinatorError
        }

        guard let format = LocalMangaFormat.detect(from: sourceURL)
            ?? LocalMangaFormat.detectWithMagicFallback(from: tempCopyURL) else {
            try? fm.removeItem(at: tempCopyURL)
            throw NSError(domain: "LocalManga", code: -1, userInfo: [NSLocalizedDescriptionKey: "不支持的文件格式，仅支持 CBZ / ZIP / PDF / EPUB"])
        }

        let archiveFileName = "\(id).\(format.rawValue)"
        let destArchiveURL = archivesDir.appendingPathComponent(archiveFileName)
        if fm.fileExists(atPath: destArchiveURL.path) {
            try? fm.removeItem(at: destArchiveURL)
        }
        try fm.moveItem(at: tempCopyURL, to: destArchiveURL)

        let attrs = try? fm.attributesOfItem(atPath: destArchiveURL.path)
        let fileSizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        let chapters: [LocalChapterRecord]
        let totalPages: Int

        switch format {
        case .cbz, .zip:
            let entries = try LocalZipArchiveReader.listImageEntries(at: destArchiveURL)
            guard !entries.isEmpty else {
                try? fm.removeItem(at: destArchiveURL)
                throw NSError(domain: "LocalManga", code: -2, userInfo: [NSLocalizedDescriptionKey: "压缩包中未发现图片"])
            }
            chapters = buildZipChapters(mangaID: id, entries: entries)
            totalPages = entries.count

            #if canImport(UIKit)
            if let firstEntry = chapters.first?.zipEntries.first,
               let rawData = try? LocalZipArchiveReader.extractData(at: destArchiveURL, entry: firstEntry),
               let img = UIImage(data: rawData) {
                saveCoverThumbnail(img, to: coversDir.appendingPathComponent("\(id).jpg"))
            }
            #endif

        case .epub:
            let parsed = try LocalEPUBArchiveReader.parse(at: destArchiveURL)
            guard !parsed.orderedPages.isEmpty else {
                try? fm.removeItem(at: destArchiveURL)
                throw NSError(domain: "LocalManga", code: -4, userInfo: [NSLocalizedDescriptionKey: "EPUB 中未发现漫画图片页面"])
            }
            if let epubTitle = parsed.title, !epubTitle.isEmpty {
                title = epubTitle
            }
            author = parsed.author
            chapters = [
                LocalChapterRecord(
                    id: "\(id)::epub",
                    title: "全本阅读",
                    number: 1,
                    zipEntries: parsed.orderedPages
                )
            ]
            totalPages = parsed.orderedPages.count

            #if canImport(UIKit)
            if let coverEntry = parsed.coverEntry ?? parsed.orderedPages.first,
               let rawData = try? LocalZipArchiveReader.extractData(at: destArchiveURL, entry: coverEntry),
               let img = UIImage(data: rawData) {
                saveCoverThumbnail(img, to: coversDir.appendingPathComponent("\(id).jpg"))
            }
            #endif

        case .pdf:
            let count = LocalPDFArchiveReader.pageCount(at: destArchiveURL)
            guard count > 0 else {
                try? fm.removeItem(at: destArchiveURL)
                throw NSError(domain: "LocalManga", code: -3, userInfo: [NSLocalizedDescriptionKey: "无效或空 PDF 文件"])
            }
            chapters = [
                LocalChapterRecord(
                    id: "\(id)::pdf",
                    title: "全本阅读",
                    number: 1,
                    zipEntries: [],
                    pdfPageCount: count
                )
            ]
            totalPages = count

            #if canImport(UIKit)
            if let coverImg = LocalPDFArchiveReader.renderPage(at: destArchiveURL, pageIndex: 0, targetLongEdge: 900) {
                saveCoverThumbnail(coverImg, to: coversDir.appendingPathComponent("\(id).jpg"))
            }
            #endif
        }

        let initialVolume = LocalVolumeRecord(
            id: id,
            title: title,
            format: format,
            archiveFileName: archiveFileName,
            fileSizeBytes: fileSizeBytes,
            pageCount: totalPages,
            chapters: chapters,
            addedAt: Date()
        )

        return LocalMangaRecord(
            id: id,
            title: title,
            author: author,
            format: format,
            archiveFileName: archiveFileName,
            fileSizeBytes: fileSizeBytes,
            pageCount: totalPages,
            chapters: chapters,
            importedAt: Date(),
            volumes: [initialVolume]
        )
    }

    private nonisolated static func buildZipChapters(
        mangaID: String,
        entries: [LocalZipImageEntry]
    ) -> [LocalChapterRecord] {
        var folderOrder: [String] = []
        var grouped: [String: [LocalZipImageEntry]] = [:]

        for entry in entries {
            let folder = entry.folderName
            if grouped[folder] == nil {
                folderOrder.append(folder)
            }
            grouped[folder, default: []].append(entry)
        }

        let sortedFolders = folderOrder.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if sortedFolders.count <= 1 {
            return [
                LocalChapterRecord(
                    id: "\(mangaID)::ch0",
                    title: "全一话",
                    number: 1,
                    zipEntries: entries
                )
            ]
        }

        return sortedFolders.enumerated().map { idx, folder in
            let folderEntries = (grouped[folder] ?? []).sorted {
                $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
            }
            let displayName: String
            if folder.isEmpty {
                displayName = "第 \(idx + 1) 话"
            } else {
                displayName = (folder as NSString).lastPathComponent
            }
            return LocalChapterRecord(
                id: "\(mangaID)::ch\(idx)",
                title: displayName,
                number: Double(idx + 1),
                zipEntries: folderEntries
            )
        }
    }

    #if canImport(UIKit)
    private nonisolated static func saveCoverThumbnail(_ image: UIImage, to url: URL) {
        let maxLongEdge: CGFloat = 720
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }

        let scale = min(1.0, maxLongEdge / max(size.width, size.height))
        let targetSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let thumb = renderer.image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        if let jpeg = thumb.jpegData(compressionQuality: 0.84) {
            try? jpeg.write(to: url, options: .atomic)
        }
    }
    #endif

    // MARK: - Persistence

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode([LocalMangaRecord].self, from: data) else {
            records = []
            syncSnapshot()
            return
        }
        // 自动过滤掉磁盘上已丢失源文件的孤立分册与记录
        var cleaned: [LocalMangaRecord] = []
        for var rec in decoded {
            let validVols = rec.resolvedVolumes.filter {
                FileManager.default.fileExists(atPath: archivesDirectory.appendingPathComponent($0.archiveFileName).path)
            }
            guard !validVols.isEmpty else { continue }
            rec.volumes = validVols
            rec.recalculateAggregates()
            cleaned.append(rec)
        }
        records = cleaned
        syncSnapshot()
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func syncSnapshot() {
        snapshotBox.replaceAll(with: records)
    }
}

private final class LocalRecordCacheBox: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: LocalMangaRecord] = [:]

    func record(for id: String) -> LocalMangaRecord? {
        lock.lock()
        defer { lock.unlock() }
        return map[id]
    }

    func allRecords() -> [LocalMangaRecord] {
        lock.lock()
        defer { lock.unlock() }
        return Array(map.values).sorted { $0.importedAt > $1.importedAt }
    }

    func replaceAll(with records: [LocalMangaRecord]) {
        let updated = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        lock.lock()
        map = updated
        lock.unlock()
    }
}
