import Foundation

/// 拷贝漫画 V3 移动端 API 客户端（支持多 API 域名自愈、全分组章节并发拉取与页序还原）
public actor CopyMangaClient {
    public static let shared = CopyMangaClient()

    public static let defaultApiBaseURL = "https://api.copy202601.com"
    public static let defaultWebReferer = "https://www.copy4000.com/"
    public static let apiVersion = "2026.11.10"

    public static let candidateApiBaseURLs: [String] = [
        "https://api.copy202601.com",
        "https://api.2025copy.com",
        "https://api.mangacopy.com",
        "https://www.copy20.com",
    ]

    public static let imageCoverHeaders: [String: String] = [
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
        "Referer": defaultWebReferer,
    ]

    private let session: URLSession
    private let explorePaginator = UniformPaginator(approxRawPageSize: 30)
    private let searchPaginator = UniformPaginator(approxRawPageSize: 30)
    private let rawLimit = 30

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 24
        config.httpMaximumConnectionsPerHost = 8
        self.session = URLSession(configuration: config)
    }

    public func resetPaginationCache(scope: PaginationCacheScope) async {
        switch scope {
        case .all:
            await explorePaginator.invalidateAll()
            await searchPaginator.invalidateAll()
        case .explore:
            await explorePaginator.invalidateAll()
        case .search:
            await searchPaginator.invalidateAll()
        }
    }

    // MARK: - Explore & Search

    public func getExplorePaged(
        sourceID: String,
        configuredBaseURL: String,
        category: String,
        page: Int
    ) async throws -> MangaPagedResult {
        let streamKey = "copymanga_explore::\(sourceID)::\(category)"
        return try await explorePaginator.fetchPaged(
            key: streamKey,
            page: max(1, page)
        ) { [weak self] rawPage in
            guard let self else {
                return RawPageResult(items: [], hasMore: false)
            }
            return try await self.fetchRawExplorePage(
                sourceID: sourceID,
                configuredBaseURL: configuredBaseURL,
                category: category,
                rawPage: rawPage
            )
        }
    }

    public func search(
        sourceID: String,
        configuredBaseURL: String,
        query: String,
        sort: MangaSearchSort,
        page: Int
    ) async throws -> [Manga] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let streamKey = "copymanga_search::\(sourceID)::\(sort.rawValue)::\(trimmed.lowercased())"
        return try await searchPaginator.fetchPage(
            key: streamKey,
            page: max(1, page)
        ) { [weak self] rawPage in
            guard let self else {
                return RawPageResult(items: [], hasMore: false)
            }
            return try await self.fetchRawSearchPage(
                sourceID: sourceID,
                configuredBaseURL: configuredBaseURL,
                query: trimmed,
                sort: sort,
                rawPage: rawPage
            )
        }
    }

    private func fetchRawExplorePage(
        sourceID: String,
        configuredBaseURL: String,
        category: String,
        rawPage: Int
    ) async throws -> RawPageResult {
        let offset = max(0, rawPage - 1) * rawLimit
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: "\(rawLimit)"),
            URLQueryItem(name: "offset", value: "\(offset)"),
        ]

        switch category {
        case "", "all", "latest":
            queryItems.append(URLQueryItem(name: "ordering", value: "-datetime_updated"))
        case "popular":
            queryItems.append(URLQueryItem(name: "ordering", value: "-popular"))
        case "korea":
            queryItems.append(URLQueryItem(name: "top", value: "korea"))
            queryItems.append(URLQueryItem(name: "ordering", value: "-datetime_updated"))
        case "japan":
            queryItems.append(URLQueryItem(name: "top", value: "japan"))
            queryItems.append(URLQueryItem(name: "ordering", value: "-datetime_updated"))
        case "finished":
            queryItems.append(URLQueryItem(name: "top", value: "finish"))
            queryItems.append(URLQueryItem(name: "ordering", value: "-popular"))
        default:
            queryItems.append(URLQueryItem(name: "theme", value: category))
            queryItems.append(URLQueryItem(name: "ordering", value: "-datetime_updated"))
        }

        let results = try await requestApiResults(
            configuredBaseURL: configuredBaseURL,
            path: "/api/v3/comics",
            queryItems: queryItems
        )
        return parseComicListResult(results, sourceID: sourceID, rawPage: rawPage)
    }

    private func fetchRawSearchPage(
        sourceID: String,
        configuredBaseURL: String,
        query: String,
        sort: MangaSearchSort,
        rawPage: Int
    ) async throws -> RawPageResult {
        let offset = max(0, rawPage - 1) * rawLimit
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "\(rawLimit)"),
            URLQueryItem(name: "offset", value: "\(offset)"),
            URLQueryItem(name: "q_type", value: ""),
        ]
        if sort == .popular || sort == .favorites {
            queryItems.append(URLQueryItem(name: "ordering", value: "-popular"))
        }
        let results = try await requestApiResults(
            configuredBaseURL: configuredBaseURL,
            path: "/api/v3/search/comic",
            queryItems: queryItems
        )
        return parseComicListResult(results, sourceID: sourceID, rawPage: rawPage)
    }

    // MARK: - Detail & Chapters

    public func getDetail(
        sourceID: String,
        configuredBaseURL: String,
        manga: Manga
    ) async throws -> (manga: Manga, chapters: [MangaChapter]) {
        let encodedID = Self.encodePathSegment(manga.id)

        // 并发拉取详情元数据与默认分组第 1 页章节，直接节省 1 轮网络往返
        async let detailTask = requestApiResults(
            configuredBaseURL: configuredBaseURL,
            path: "/api/v3/comic2/\(encodedID)",
            queryItems: [URLQueryItem(name: "platform", value: "1")]
        )
        async let defaultGroupFirstPageTask = fetchChapterGroupAllPages(
            configuredBaseURL: configuredBaseURL,
            comicPathWord: manga.id,
            groupPathWord: "default",
            groupDisplayName: nil
        )

        let detailResults = try await detailTask
        let defaultChapters = (try? await defaultGroupFirstPageTask) ?? []

        var updatedManga = manga
        var extraGroupSpecs: [(pathWord: String, name: String)] = []

        if let dict = detailResults as? [String: Any] {
            if let comicDict = dict["comic"] as? [String: Any] {
                updatedManga = buildManga(
                    from: comicDict,
                    sourceID: sourceID,
                    fallback: manga
                )
            }
            if let groupsDict = dict["groups"] as? [String: Any] {
                for (key, rawGroup) in groupsDict where key != "default" {
                    if let gMap = rawGroup as? [String: Any] {
                        let pathWord = (gMap["path_word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? key
                        let displayName = (gMap["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? key
                        if !pathWord.isEmpty {
                            extraGroupSpecs.append((pathWord, displayName))
                        }
                    }
                }
                extraGroupSpecs.sort { $0.pathWord < $1.pathWord }
            }
        }

        var allChapters = defaultChapters
        for groupSpec in extraGroupSpecs {
            if let groupChapters = try? await fetchChapterGroupAllPages(
                configuredBaseURL: configuredBaseURL,
                comicPathWord: manga.id,
                groupPathWord: groupSpec.pathWord,
                groupDisplayName: groupSpec.name
            ), !groupChapters.isEmpty {
                let startNumber = Double(allChapters.count)
                for (offset, var ch) in groupChapters.enumerated() {
                    ch.number = startNumber + Double(offset + 1)
                    allChapters.append(ch)
                }
            }
        }

        return (updatedManga, allChapters)
    }

    private func fetchChapterGroupAllPages(
        configuredBaseURL: String,
        comicPathWord: String,
        groupPathWord: String,
        groupDisplayName: String?
    ) async throws -> [MangaChapter] {
        let pageSize = 100
        let maxConcurrent = 4
        let encodedComic = Self.encodePathSegment(comicPathWord)
        let encodedGroup = Self.encodePathSegment(groupPathWord)
        let path = "/api/v3/comic/\(encodedComic)/group/\(encodedGroup)/chapters"

        let firstResult = try await requestApiResults(
            configuredBaseURL: configuredBaseURL,
            path: path,
            queryItems: [
                URLQueryItem(name: "limit", value: "\(pageSize)"),
                URLQueryItem(name: "offset", value: "0"),
            ]
        )
        guard let firstDict = firstResult as? [String: Any],
              let firstList = firstDict["list"] as? [[String: Any]],
              !firstList.isEmpty else {
            return []
        }

        var chapters = parseChapterBatch(
            firstList,
            comicPathWord: comicPathWord,
            groupDisplayName: groupDisplayName,
            baseOrder: 0
        )

        let total = Self.intValue(firstDict["total"]) ?? chapters.count
        guard firstList.count < total else {
            return chapters
        }

        let offsets = Array(stride(from: pageSize, to: total, by: pageSize))
        var batchStart = 0
        while batchStart < offsets.count {
            let batchEnd = min(batchStart + maxConcurrent, offsets.count)
            let currentBatch = Array(offsets[batchStart..<batchEnd])

            let batchLists: [(offset: Int, list: [[String: Any]])] = try await withThrowingTaskGroup(
                of: (Int, [[String: Any]]).self
            ) { group in
                for off in currentBatch {
                    group.addTask {
                        let res = try await self.requestApiResults(
                            configuredBaseURL: configuredBaseURL,
                            path: path,
                            queryItems: [
                                URLQueryItem(name: "limit", value: "\(pageSize)"),
                                URLQueryItem(name: "offset", value: "\(off)"),
                            ]
                        )
                        let list = (res as? [String: Any])?["list"] as? [[String: Any]] ?? []
                        return (off, list)
                    }
                }
                var collected: [(Int, [[String: Any]])] = []
                for try await pair in group {
                    collected.append(pair)
                }
                return collected.sorted { $0.0 < $1.0 }
            }

            var reachedEmpty = false
            for entry in batchLists {
                if entry.list.isEmpty {
                    reachedEmpty = true
                    break
                }
                let parsed = parseChapterBatch(
                    entry.list,
                    comicPathWord: comicPathWord,
                    groupDisplayName: groupDisplayName,
                    baseOrder: chapters.count
                )
                chapters.append(contentsOf: parsed)
            }
            if reachedEmpty { break }
            batchStart = batchEnd
        }

        return chapters
    }

    private func parseChapterBatch(
        _ rawList: [[String: Any]],
        comicPathWord: String,
        groupDisplayName: String?,
        baseOrder: Int
    ) -> [MangaChapter] {
        var result: [MangaChapter] = []
        result.reserveCapacity(rawList.count)
        for item in rawList {
            guard let rawName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawName.isEmpty,
                  let uuid = (item["uuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !uuid.isEmpty else {
                continue
            }
            let title: String
            if let groupName = groupDisplayName,
               !groupName.isEmpty,
               groupName != "默認",
               groupName != "默认",
               !rawName.contains(groupName) {
                title = "[\(groupName)] \(rawName)"
            } else {
                title = rawName
            }
            let updatedAt = (item["datetime_created"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let order = baseOrder + result.count + 1
            result.append(
                MangaChapter(
                    id: "\(comicPathWord)/\(uuid)",
                    mangaID: comicPathWord,
                    title: title,
                    number: Double(order),
                    updatedAt: updatedAt
                )
            )
        }
        return result
    }

    // MARK: - Chapter Pages

    public func getChapterPages(
        configuredBaseURL: String,
        chapter: MangaChapter
    ) async throws -> [MangaPage] {
        let (comicPathWord, chapterUUID) = Self.extractChapterIdentifiers(from: chapter)
        guard !comicPathWord.isEmpty, !chapterUUID.isEmpty else {
            throw MangaSourceError.invalidURL(chapter.id)
        }

        let path = "/api/v3/comic/\(Self.encodePathSegment(comicPathWord))/chapter/\(Self.encodePathSegment(chapterUUID))"
        let results = try await requestApiResults(
            configuredBaseURL: configuredBaseURL,
            path: path,
            queryItems: [URLQueryItem(name: "platform", value: "1")]
        )

        guard let dict = results as? [String: Any],
              let chapterDict = dict["chapter"] as? [String: Any],
              let contents = chapterDict["contents"] as? [[String: Any]],
              !contents.isEmpty else {
            throw MangaSourceError.decodingFailed("拷贝漫画章节内容为空")
        }

        var rawURLs: [String] = []
        rawURLs.reserveCapacity(contents.count)
        for item in contents {
            if let urlStr = (item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !urlStr.isEmpty {
                rawURLs.append(Self.normalizeURL(urlStr))
            }
        }
        guard !rawURLs.isEmpty else {
            throw MangaSourceError.decodingFailed("拷贝漫画未解析到有效图片地址")
        }

        // 若服务端携带 words 页序重排索引表，则还原真实物理阅读页序
        let orderedURLs: [String]
        if let rawWords = chapterDict["words"] as? [Any] {
            let wordIndices = rawWords.compactMap { Self.intValue($0) }
            if wordIndices.count == rawURLs.count,
               Set(wordIndices) == Set(0..<rawURLs.count) {
                var reordered = Array(repeating: "", count: rawURLs.count)
                for (srcPos, targetIdx) in wordIndices.enumerated() {
                    reordered[targetIdx] = rawURLs[srcPos]
                }
                orderedURLs = reordered
            } else {
                orderedURLs = rawURLs
            }
        } else {
            orderedURLs = rawURLs
        }

        return orderedURLs.enumerated().map { idx, url in
            MangaPage(index: idx, imageURL: url, headers: Self.imageCoverHeaders)
        }
    }

    private static func extractChapterIdentifiers(from chapter: MangaChapter) -> (comic: String, uuid: String) {
        let raw = chapter.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: raw), url.scheme != nil {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if let marker = parts.lastIndex(of: "chapter"), marker >= 1, marker + 1 < parts.count {
                return (parts[marker - 1], parts[marker + 1])
            }
        }
        let slashParts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if slashParts.count >= 2 {
            return (slashParts[slashParts.count - 2], slashParts[slashParts.count - 1])
        }
        return (chapter.mangaID, raw)
    }

    // MARK: - Network & Multi-Endpoint Failover

    private func orderedApiBases(configuredBaseURL: String) async -> [String] {
        var bases: [String] = []
        func appendUnique(_ raw: String?) {
            guard let clean = OnlineEndpointStore.sanitizeBaseURL(raw), !bases.contains(clean) else { return }
            bases.append(clean)
        }

        // 若用户在源设置中自定义了专门的拷贝 API 节点（非默认网页展示域名），优先尝试
        if let custom = OnlineEndpointStore.sanitizeBaseURL(configuredBaseURL),
           !custom.contains("copy4000.com") {
            appendUnique(custom)
        }
        appendUnique(await OnlineEndpointStore.shared.currentCopyMangaApiBase())
        for fallback in Self.candidateApiBaseURLs {
            appendUnique(fallback)
        }
        return bases
    }

    private func requestApiResults(
        configuredBaseURL: String,
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> Any {
        let candidates = await orderedApiBases(configuredBaseURL: configuredBaseURL)
        var lastError: Error = MangaSourceError.sourceNotFound

        for base in candidates {
            try Task.checkCancellation()
            guard var comps = URLComponents(string: base + path) else { continue }
            if !queryItems.isEmpty {
                comps.queryItems = queryItems
            }
            guard let url = comps.url else { continue }

            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 11
            req.setValue("COPY/3.1.1", forHTTPHeaderField: "User-Agent")
            req.setValue(Self.apiVersion, forHTTPHeaderField: "version")
            req.setValue("1", forHTTPHeaderField: "platform")
            req.setValue("1", forHTTPHeaderField: "region")
            req.setValue("1", forHTTPHeaderField: "webp")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue(Self.defaultWebReferer, forHTTPHeaderField: "Referer")

            do {
                let (data, response) = try await session.data(for: req)
                try Task.checkCancellation()
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw MangaSourceError.httpError(http.statusCode)
                }
                guard let envelope = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                    throw MangaSourceError.decodingFailed("拷贝漫画响应根节点非 JSON 对象")
                }
                let code = Self.intValue(envelope["code"]) ?? 0
                guard code == 200 else {
                    let msg = (envelope["message"] as? String) ?? "code \(code)"
                    throw MangaSourceError.decodingFailed("拷贝漫画接口返回：\(msg)")
                }
                let results = try CopyMangaCrypto.unwrapResults(from: envelope)
                await OnlineEndpointStore.shared.updateCopyMangaApiBase(base)
                return results
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    // MARK: - Model Mapping

    private func parseComicListResult(
        _ results: Any,
        sourceID: String,
        rawPage: Int
    ) -> RawPageResult {
        guard let dict = results as? [String: Any],
              let list = dict["list"] as? [[String: Any]] else {
            return RawPageResult(items: [], hasMore: false)
        }

        var items: [Manga] = []
        items.reserveCapacity(list.count)
        for entry in list {
            guard let id = (entry["path_word"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  let title = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else {
                continue
            }
            let base = Manga(id: id, sourceID: sourceID, title: title)
            items.append(buildManga(from: entry, sourceID: sourceID, fallback: base))
        }

        let total = Self.intValue(dict["total"])
        let hasMore: Bool
        if let total, total > 0 {
            hasMore = (rawPage * rawLimit) < total
        } else {
            hasMore = items.count >= rawLimit
        }
        return RawPageResult(items: items, hasMore: hasMore, totalItems: total)
    }

    private func buildManga(
        from data: [String: Any],
        sourceID: String,
        fallback: Manga
    ) -> Manga {
        let id = Self.nonEmptyString(data["path_word"]) ?? fallback.id
        let title = Self.nonEmptyString(data["name"]) ?? fallback.title

        var authorNames: [String] = []
        if let authors = data["author"] as? [[String: Any]] {
            for a in authors {
                if let name = Self.nonEmptyString(a["name"]), !authorNames.contains(name) {
                    authorNames.append(name)
                }
            }
        }
        let authorAlias = Self.nonEmptyString(data["author_alias"])
        let resolvedAuthor: String
        if !authorNames.isEmpty {
            resolvedAuthor = authorNames.joined(separator: "、")
        } else if let authorAlias {
            resolvedAuthor = authorAlias
        } else {
            resolvedAuthor = fallback.author
        }

        var tags: [String] = []
        if let regionLabel = Self.extractDisplayText(data["region"]), !regionLabel.isEmpty {
            if regionLabel.contains("韓") || regionLabel.contains("韩") {
                tags.append("韩漫")
            } else if regionLabel.contains("日") {
                tags.append("日漫")
            } else {
                tags.append(regionLabel)
            }
        }
        if let themes = data["theme"] as? [[String: Any]] {
            for t in themes {
                if let name = Self.nonEmptyString(t["name"]), !tags.contains(name) {
                    tags.append(name)
                }
            }
        }
        if tags.isEmpty {
            tags = fallback.tags
        }

        let rawCover = Self.nonEmptyString(data["cover"])
        let coverURL = rawCover.map(Self.normalizeURL) ?? fallback.coverURL

        let brief = Self.nonEmptyString(data["brief"]) ?? fallback.summary

        let rawStatus = Self.extractDisplayText(data["status"]) ?? ""
        let lastChapterName: String? = {
            if let lastMap = data["last_chapter"] as? [String: Any] {
                return Self.nonEmptyString(lastMap["name"])
            }
            return Self.nonEmptyString(data["last_chapter"])
        }()

        let statusText: String
        if rawStatus.contains("完结") || rawStatus.contains("完結") {
            statusText = "已完结"
        } else if let lastChapterName {
            statusText = "连载中 · \(lastChapterName)"
        } else if !fallback.statusText.isEmpty {
            statusText = fallback.statusText
        } else {
            statusText = "连载中"
        }

        return Manga(
            id: id,
            sourceID: sourceID,
            title: title,
            author: resolvedAuthor,
            coverURL: coverURL,
            coverHeaders: Self.imageCoverHeaders,
            summary: brief,
            tags: tags,
            statusText: statusText
        )
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func extractDisplayText(_ value: Any?) -> String? {
        if let dict = value as? [String: Any] {
            return nonEmptyString(dict["display"])
                ?? nonEmptyString(dict["name"])
                ?? nonEmptyString(dict["title"])
        }
        return nonEmptyString(value)
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if trimmed.hasPrefix("/") {
            return "https://www.copy4000.com" + trimmed
        }
        return trimmed
    }

    private static func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}
