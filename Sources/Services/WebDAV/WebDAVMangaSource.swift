import Foundation

/// WebDAV 标准漫画图源适配器
/// 实现 `MangaSourceProtocol`，无缝对接发现页、漫画详情、书架收藏、足迹、离线缓存与流式阅读器：
/// - 支持散图文件夹（单话全图 / 子目录自动分话）
/// - 支持远端 `.zip` / `.cbz` / `.epub` 通过 HTTP Range 206 流式索引与按页切片读取（支持 3GB+ 大包秒开）
/// - 支持多卷归档文件夹自动聚合为多册合集
public struct WebDAVMangaSource: MangaSourceProtocol {
    public let config: MangaSourceConfig
    public let serverID: String

    public init(config: MangaSourceConfig, serverID: String? = nil) {
        self.config = config
        self.serverID = serverID
            ?? WebDAVServerConfig.serverID(fromMangaSourceID: config.id)
            ?? config.id
    }

    public init(serverConfig: WebDAVServerConfig) {
        self.config = MangaSourceConfig(
            id: serverConfig.mangaSourceID,
            name: serverConfig.name,
            kind: .webdav,
            baseURL: serverConfig.displayAddressSummary,
            isEnabled: serverConfig.showInDiscover
        )
        self.serverID = serverConfig.id
    }

    public var exploreCategories: [MangaCategoryOption] {
        [
            MangaCategoryOption(id: "all", title: "全部内容"),
            MangaCategoryOption(id: "dirs", title: "仅文件夹"),
            MangaCategoryOption(id: "archives", title: "仅压缩包"),
        ]
    }

    // MARK: - 发现页根目录扫描

    public func fetchPopular(page: Int) async throws -> [Manga] {
        try await fetchPopular(category: "all", page: page)
    }

    public func fetchPopular(category: String, page: Int) async throws -> [Manga] {
        let result = try await fetchPopularPaged(category: category, page: page)
        return result.items
    }

    public func fetchPopularPaged(page: Int) async throws -> MangaPagedResult {
        try await fetchPopularPaged(category: "all", page: page)
    }

    public func fetchPopularPaged(category: String, page: Int) async throws -> MangaPagedResult {
        guard page == 1 else {
            return MangaPagedResult(items: [], totalPages: 1, totalItems: 0, hasMore: false)
        }
        let items = try await WebDAVClient.shared.listDirectory(serverID: serverID, relativePath: "/")
        let built = await buildMangaListFromDirectory(
            folderPath: "/",
            folderTitle: config.name,
            items: items,
            category: category
        )
        return MangaPagedResult(
            items: built,
            totalPages: 1,
            totalItems: built.count,
            hasMore: false
        )
    }

    public func search(query: String, page: Int) async throws -> [Manga] {
        guard page == 1 else { return [] }
        let kw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootItems = try await WebDAVClient.shared.listDirectory(serverID: serverID, relativePath: "/")
        var pool = await buildMangaListFromDirectory(
            folderPath: "/",
            folderTitle: config.name,
            items: rootItems,
            category: "all"
        )

        // 若根目录文件夹不多，向下探测 1 层子目录中的压缩包与分话目录以扩展检索命中率
        let subDirs = rootItems.filter(\.isDirectory).prefix(10)
        for dir in subDirs {
            if let subItems = try? await WebDAVClient.shared.listDirectory(serverID: serverID, relativePath: dir.relativePath) {
                for item in subItems where item.isStreamableZipArchive {
                    pool.append(await Self.makeMangaForArchive(
                        serverID: serverID,
                        sourceID: config.id,
                        item: item,
                        preloadCover: false
                    ))
                }
            }
        }

        guard !kw.isEmpty else { return pool }
        return pool.filter {
            $0.title.localizedCaseInsensitiveContains(kw)
                || $0.tags.contains(where: { $0.localizedCaseInsensitiveContains(kw) })
        }
    }

    // MARK: - 漫画详情与章节解析

    public func fetchDetail(for manga: Manga) async throws -> (manga: Manga, chapters: [MangaChapter]) {
        guard let desc = WebDAVMangaDescriptor.decode(from: manga.id) else {
            // 兜底把 manga.id 当作路径
            let fallbackDesc = WebDAVMangaDescriptor(serverID: serverID, remotePath: "/", kind: .imageFolder)
            let chapters = try await resolveChapters(for: fallbackDesc, mangaTitle: manga.title)
            return (manga, chapters)
        }

        let chapters = try await resolveChapters(for: desc, mangaTitle: manga.title)
        var updated = manga

        // 如果漫画尚无封面，从首个可用章节自动推导首张封面图（零整包下载）
        if updated.coverURL.isEmpty, let firstChapter = chapters.first {
            if let pages = try? await fetchPages(for: firstChapter), let firstPage = pages.first {
                updated.coverURL = firstPage.imageURL
            }
        }
        return (updated, chapters)
    }

    public func fetchChapters(for manga: Manga) async throws -> [MangaChapter] {
        let (_, chapters) = try await fetchDetail(for: manga)
        return chapters
    }

    private func resolveChapters(for desc: WebDAVMangaDescriptor, mangaTitle: String) async throws -> [MangaChapter] {
        switch desc.kind {
        case .archiveFile:
            let index = try await WebDAVZipStreamer.shared.loadIndex(
                serverID: desc.serverID,
                remotePath: desc.remotePath,
                knownSize: desc.size,
                knownETag: desc.eTag
            )
            return Self.buildArchiveChapters(
                serverID: desc.serverID,
                archivePath: desc.remotePath,
                archiveTitle: mangaTitle,
                index: index
            )

        case .imageFolder:
            let items = try await WebDAVClient.shared.listDirectory(
                serverID: desc.serverID,
                relativePath: desc.remotePath
            )
            var directImages = items.filter(\.isImageFile)
            directImages.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            let subDirs = items.filter(\.isDirectory)
            let subArchives = items.filter(\.isStreamableZipArchive)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

            var chapters: [MangaChapter] = []

            if !directImages.isEmpty {
                let title = (subDirs.isEmpty && subArchives.isEmpty)
                    ? "全一册（\(directImages.count) 页）"
                    : "根目录正文（\(directImages.count) 页）"
                let chDesc = WebDAVChapterDescriptor(
                    kind: .remoteFolderImages,
                    serverID: desc.serverID,
                    remotePath: desc.remotePath
                )
                chapters.append(MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: desc.encodedID(),
                    title: title,
                    number: 0,
                    updatedAt: "\(directImages.count) 页"
                ))
            }

            // 展开一级子目录为分话（保持目录自然顺序）
            for (idx, subDir) in subDirs.enumerated() {
                let chDesc = WebDAVChapterDescriptor(
                    kind: .remoteFolderImages,
                    serverID: desc.serverID,
                    remotePath: subDir.relativePath
                )
                chapters.append(MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: desc.encodedID(),
                    title: subDir.name,
                    number: Double(idx + 1),
                    updatedAt: "文件夹"
                ))
            }

            // 如果文件夹里还散落了压缩包，也一并作为分册列出
            for (idx, arc) in subArchives.enumerated() {
                let chDesc = WebDAVChapterDescriptor(
                    kind: .remoteWholeArchive,
                    serverID: desc.serverID,
                    remotePath: arc.relativePath,
                    size: arc.size,
                    eTag: arc.eTag
                )
                let cleanTitle = (arc.name as NSString).deletingPathExtension
                chapters.append(MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: desc.encodedID(),
                    title: cleanTitle,
                    number: Double(subDirs.count + idx + 1),
                    updatedAt: "\(arc.fileExtension.uppercased()) · \(Self.formatBytes(arc.size))"
                ))
            }

            return chapters

        case .volumeCollectionFolder:
            let items = try await WebDAVClient.shared.listDirectory(
                serverID: desc.serverID,
                relativePath: desc.remotePath
            )
            let archives = items.filter(\.isStreamableZipArchive)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let subDirs = items.filter(\.isDirectory)

            var chapters: [MangaChapter] = []
            for (idx, arc) in archives.enumerated() {
                let chDesc = WebDAVChapterDescriptor(
                    kind: .remoteWholeArchive,
                    serverID: desc.serverID,
                    remotePath: arc.relativePath,
                    size: arc.size,
                    eTag: arc.eTag
                )
                let cleanTitle = (arc.name as NSString).deletingPathExtension
                chapters.append(MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: desc.encodedID(),
                    title: cleanTitle,
                    number: Double(idx + 1),
                    updatedAt: "\(arc.fileExtension.uppercased()) · \(Self.formatBytes(arc.size))"
                ))
            }
            for (idx, dir) in subDirs.enumerated() {
                let chDesc = WebDAVChapterDescriptor(
                    kind: .remoteFolderImages,
                    serverID: desc.serverID,
                    remotePath: dir.relativePath
                )
                chapters.append(MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: desc.encodedID(),
                    title: dir.name,
                    number: Double(archives.count + idx + 1),
                    updatedAt: "文件夹"
                ))
            }
            return chapters
        }
    }

    // MARK: - 章节页面加载

    public func fetchPages(for chapter: MangaChapter) async throws -> [MangaPage] {
        guard let chDesc = WebDAVChapterDescriptor.decode(from: chapter.id) else {
            return []
        }

        switch chDesc.kind {
        case .remoteFolderImages:
            let items = try await WebDAVClient.shared.listDirectory(
                serverID: chDesc.serverID,
                relativePath: chDesc.remotePath
            )
            var images = items.filter(\.isImageFile)
            images.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return images.enumerated().map { idx, img in
                MangaPage(
                    index: idx,
                    imageURL: WebDAVURLCodec.imageURLString(
                        serverID: chDesc.serverID,
                        remotePath: img.relativePath
                    )
                )
            }

        case .remoteArchiveSection:
            let index = try await WebDAVZipStreamer.shared.loadIndex(
                serverID: chDesc.serverID,
                remotePath: chDesc.remotePath,
                knownSize: chDesc.size,
                knownETag: chDesc.eTag
            )
            let filteredEntries: [LocalZipImageEntry]
            if let folder = chDesc.subFolderInArchive {
                filteredEntries = index.entries.filter { $0.folderName == folder }
            } else {
                filteredEntries = index.entries
            }
            return filteredEntries.enumerated().map { idx, entry in
                MangaPage(
                    index: idx,
                    imageURL: WebDAVURLCodec.zipEntryURLString(
                        serverID: chDesc.serverID,
                        archivePath: chDesc.remotePath,
                        entry: entry,
                        archiveFileSize: index.fileSize
                    )
                )
            }

        case .remoteWholeArchive:
            let index = try await WebDAVZipStreamer.shared.loadIndex(
                serverID: chDesc.serverID,
                remotePath: chDesc.remotePath,
                knownSize: chDesc.size,
                knownETag: chDesc.eTag
            )
            return index.entries.enumerated().map { idx, entry in
                MangaPage(
                    index: idx,
                    imageURL: WebDAVURLCodec.zipEntryURLString(
                        serverID: chDesc.serverID,
                        archivePath: chDesc.remotePath,
                        entry: entry,
                        archiveFileSize: index.fileSize
                    )
                )
            }
        }
    }

    // MARK: - 列表构造与静态工厂方法（共 DiscoverView 与 WebDAVBrowserView 复用）

    private func buildMangaListFromDirectory(
        folderPath: String,
        folderTitle: String,
        items: [WebDAVFileItem],
        category: String
    ) async -> [Manga] {
        var result: [Manga] = []

        let directImages = items.filter(\.isImageFile)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let dirs = items.filter(\.isDirectory)
        let archives = items.filter(\.isStreamableZipArchive)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // 1. 如果当前目录直接铺有散图（典型场景：chfsgui 直接共享了某一部漫画文件夹），生成直读条目
        if category == "all" && !directImages.isEmpty {
            let desc = WebDAVMangaDescriptor(
                serverID: serverID,
                remotePath: folderPath,
                kind: .imageFolder
            )
            let firstCover = WebDAVURLCodec.imageURLString(
                serverID: serverID,
                remotePath: directImages[0].relativePath
            )
            result.append(Manga(
                id: desc.encodedID(),
                sourceID: config.id,
                title: folderTitle,
                author: "WebDAV · \(config.name)",
                coverURL: firstCover,
                summary: "来自 WebDAV 散图目录 \(folderPath)（共 \(directImages.count) 张图片）",
                tags: ["WebDAV", "散图直读", "\(directImages.count)P"],
                statusText: ""
            ))
        }

        // 2. 子文件夹（受控探测前 16 个目录首图/子项以便在发现页呈现精美海报）
        if category == "all" || category == "dirs" {
            let cappedDirs = Array(dirs.prefix(24))
            var dirCoverMap: [String: String] = [:]
            var dirSubtitleMap: [String: String] = [:]

            await withTaskGroup(of: (String, String, String).self) { group in
                var iter = cappedDirs.prefix(12).makeIterator()
                for _ in 0..<4 {
                    if let d = iter.next() {
                        group.addTask {
                            await Self.probeDirectoryPreview(serverID: self.serverID, dir: d)
                        }
                    }
                }
                while let (path, cover, note) = await group.next() {
                    dirCoverMap[path] = cover
                    dirSubtitleMap[path] = note
                    if let next = iter.next() {
                        group.addTask {
                            await Self.probeDirectoryPreview(serverID: self.serverID, dir: next)
                        }
                    }
                }
            }

            for dir in cappedDirs {
                let desc = WebDAVMangaDescriptor(
                    serverID: serverID,
                    remotePath: dir.relativePath,
                    kind: .imageFolder
                )
                let note = dirSubtitleMap[dir.relativePath] ?? "文件夹"
                result.append(Manga(
                    id: desc.encodedID(),
                    sourceID: config.id,
                    title: dir.name,
                    author: "WebDAV · \(config.name)",
                    coverURL: dirCoverMap[dir.relativePath] ?? "",
                    summary: "WebDAV 远端目录 \(dir.relativePath)",
                    tags: ["WebDAV", note],
                    statusText: ""
                ))
            }
        }

        // 3. 流式 ZIP / CBZ / EPUB 压缩包
        if category == "all" || category == "archives" {
            let cappedArchives = Array(archives.prefix(24))
            var archiveCovers: [String: String] = [:]

            // 受控并发 Range 提取前 8 个压缩包的第一页作海报封面，其余按需点击进入时提取
            let serverAllowRange = WebDAVServerStore.snapshotConfig(for: serverID)?.supportRangeRequest ?? true
            if serverAllowRange {
                await withTaskGroup(of: (String, String?).self) { group in
                    for arc in cappedArchives.prefix(8) {
                        group.addTask {
                            let m = await Self.makeMangaForArchive(
                                serverID: self.serverID,
                                sourceID: self.config.id,
                                item: arc,
                                preloadCover: true
                            )
                            return (arc.relativePath, m.coverURL.isEmpty ? nil : m.coverURL)
                        }
                    }
                    for await (path, cover) in group {
                        if let cover { archiveCovers[path] = cover }
                    }
                }
            }

            for arc in cappedArchives {
                var manga = await Self.makeMangaForArchive(
                    serverID: serverID,
                    sourceID: config.id,
                    item: arc,
                    preloadCover: false
                )
                if let cov = archiveCovers[arc.relativePath] {
                    manga.coverURL = cov
                }
                result.append(manga)
            }
        }

        return result
    }

    private static func probeDirectoryPreview(
        serverID: String,
        dir: WebDAVFileItem
    ) async -> (String, String, String) {
        guard let subItems = try? await WebDAVClient.shared.listDirectory(
            serverID: serverID,
            relativePath: dir.relativePath
        ) else {
            return (dir.relativePath, "", "文件夹")
        }

        let imgs = subItems.filter(\.isImageFile)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let first = imgs.first {
            return (
                dir.relativePath,
                WebDAVURLCodec.imageURLString(serverID: serverID, remotePath: first.relativePath),
                "\(imgs.count) 张图片"
            )
        }

        let subDirs = subItems.filter(\.isDirectory)
        let subArcs = subItems.filter(\.isStreamableZipArchive)
        if !subArcs.isEmpty {
            return (dir.relativePath, "", "\(subArcs.count) 个压缩包")
        }
        if !subDirs.isEmpty {
            return (dir.relativePath, "", "\(subDirs.count) 个子话")
        }
        return (dir.relativePath, "", "文件夹")
    }

    public static func makeMangaForArchive(
        serverID: String,
        sourceID: String? = nil,
        item: WebDAVFileItem,
        preloadCover: Bool = false
    ) async -> Manga {
        let resolvedSourceID = sourceID ?? WebDAVServerConfig.mangaSourceID(for: serverID)
        let desc = WebDAVMangaDescriptor(
            serverID: serverID,
            remotePath: item.relativePath,
            kind: .archiveFile,
            size: item.size,
            eTag: item.eTag
        )

        var coverURL = ""
        if preloadCover,
           let index = try? await WebDAVZipStreamer.shared.loadIndex(
               serverID: serverID,
               remotePath: item.relativePath,
               knownSize: item.size,
               knownETag: item.eTag
           ),
           let firstEntry = index.entries.first {
            coverURL = WebDAVURLCodec.zipEntryURLString(
                serverID: serverID,
                archivePath: item.relativePath,
                entry: firstEntry,
                archiveFileSize: index.fileSize
            )
        }

        let cleanTitle = (item.name as NSString).deletingPathExtension
        let extTag = item.fileExtension.uppercased()
        let sizeText = formatBytes(item.size)
        return Manga(
            id: desc.encodedID(),
            sourceID: resolvedSourceID,
            title: cleanTitle.isEmpty ? item.name : cleanTitle,
            author: "WebDAV 流式归档",
            coverURL: coverURL,
            summary: "WebDAV 压缩包：\(item.relativePath)（\(sizeText)，支持 HTTP Range 秒开流式阅读）",
            tags: ["WebDAV", extTag, sizeText],
            statusText: ""
        )
    }

    public static func makeMangaForFolder(
        serverID: String,
        folderPath: String,
        folderName: String,
        directImages: [WebDAVFileItem],
        subDirectoriesCount: Int = 0
    ) -> Manga {
        let desc = WebDAVMangaDescriptor(
            serverID: serverID,
            remotePath: folderPath,
            kind: .imageFolder
        )
        let sortedImgs = directImages.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let coverURL = sortedImgs.first.map {
            WebDAVURLCodec.imageURLString(serverID: serverID, remotePath: $0.relativePath)
        } ?? ""

        var tags = ["WebDAV", "文件夹"]
        if !sortedImgs.isEmpty {
            tags.append("\(sortedImgs.count)P")
        }
        if subDirectoriesCount > 0 {
            tags.append("\(subDirectoriesCount) 个子目录")
        }

        return Manga(
            id: desc.encodedID(),
            sourceID: WebDAVServerConfig.mangaSourceID(for: serverID),
            title: folderName,
            author: "WebDAV 远端目录",
            coverURL: coverURL,
            summary: "WebDAV 目录直读：\(folderPath)",
            tags: tags,
            statusText: ""
        )
    }

    public static func makeMangaForVolumeCollection(
        serverID: String,
        folderPath: String,
        folderName: String,
        archiveCount: Int
    ) -> Manga {
        let desc = WebDAVMangaDescriptor(
            serverID: serverID,
            remotePath: folderPath,
            kind: .volumeCollectionFolder
        )
        return Manga(
            id: desc.encodedID(),
            sourceID: WebDAVServerConfig.mangaSourceID(for: serverID),
            title: folderName,
            author: "WebDAV 合集",
            coverURL: "",
            summary: "包含 \(archiveCount) 个远端分册的 WebDAV 漫画合集：\(folderPath)",
            tags: ["WebDAV", "合集", "\(archiveCount) 册"],
            statusText: ""
        )
    }

    // MARK: - 压缩包章节自动划分（按内部子目录自然分组）

    private static func buildArchiveChapters(
        serverID: String,
        archivePath: String,
        archiveTitle: String,
        index: WebDAVZipIndex
    ) -> [MangaChapter] {
        let mangaID = WebDAVMangaDescriptor(
            serverID: serverID,
            remotePath: archivePath,
            kind: .archiveFile,
            size: Int64(index.fileSize),
            eTag: index.eTag
        ).encodedID()

        var grouped: [String: [LocalZipImageEntry]] = [:]
        for entry in index.entries {
            grouped[entry.folderName, default: []].append(entry)
        }

        // 只有一个目录层级（全部图片平铺，或包内只有唯一一层套壳文件夹）
        if grouped.count <= 1 {
            let chDesc = WebDAVChapterDescriptor(
                kind: .remoteArchiveSection,
                serverID: serverID,
                remotePath: archivePath,
                subFolderInArchive: nil,
                size: Int64(index.fileSize),
                eTag: index.eTag
            )
            return [
                MangaChapter(
                    id: chDesc.encodedID(),
                    mangaID: mangaID,
                    title: "全一册（\(index.entries.count) 页）",
                    number: 1,
                    updatedAt: "\(formatBytes(Int64(index.fileSize))) · 流式"
                )
            ]
        }

        let sortedFolders = grouped.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        return sortedFolders.enumerated().map { idx, folder in
            let pageCount = grouped[folder]?.count ?? 0
            let title: String
            if folder.isEmpty {
                title = "\(archiveTitle) · 散图（\(pageCount) 页）"
            } else {
                title = (folder as NSString).lastPathComponent
            }
            let chDesc = WebDAVChapterDescriptor(
                kind: .remoteArchiveSection,
                serverID: serverID,
                remotePath: archivePath,
                subFolderInArchive: folder,
                size: Int64(index.fileSize),
                eTag: index.eTag
            )
            return MangaChapter(
                id: chDesc.encodedID(),
                mangaID: mangaID,
                title: title,
                number: Double(idx + 1),
                updatedAt: "\(pageCount) 页"
            )
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024.0 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024.0)
    }
}
