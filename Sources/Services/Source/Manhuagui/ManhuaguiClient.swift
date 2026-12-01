import Foundation
import SwiftSoup

/// 漫画柜客户端（支持多镜像节点自愈、真分页检索、__VIEWSTATE 受限隐藏目录自动解锁与章节图片解码）
public actor ManhuaguiClient {
    public static let shared = ManhuaguiClient()

    public static let defaultBaseURL = "https://www.manhuagui.com"
    public static let candidateBaseURLs: [String] = [
        "https://www.manhuagui.com",
        "https://tw.manhuagui.com",
        "https://www.mhgui.com",
    ]

    public static let defaultUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static let imageRefererHeaders: [String: String] = [
        "User-Agent": defaultUserAgent,
        "Referer": "https://www.manhuagui.com/",
    ]

    private static let comicIDRegex = try! NSRegularExpression(
        pattern: #"/comic/(\d+)"#,
        options: []
    )
    private static let chapterPathRegex = try! NSRegularExpression(
        pattern: #"/comic/(\d+)/(\d+)\.html"#,
        options: []
    )
    private static let totalCountRegex = try! NSRegularExpression(
        pattern: #"共\s*(\d+)\s*[部本条]"#,
        options: []
    )
    private static let pageNumberRegex = try! NSRegularExpression(
        pattern: #"(?:index_p|update_p|view_p|_p)(\d+)\.html"#,
        options: []
    )

    private let session: URLSession
    private let explorePaginator = UniformPaginator(approxRawPageSize: 42)
    private let searchPaginator = UniformPaginator(approxRawPageSize: 10)

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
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
        let streamKey = "manhuagui_explore::\(sourceID)::\(category)"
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
        let streamKey = "manhuagui_search::\(sourceID)::\(sort.rawValue)::\(trimmed.lowercased())"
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
        let p = max(1, rawPage)
        let path: String
        switch category {
        case "", "all", "update":
            path = p == 1 ? "/list/update.html" : "/list/update_p\(p).html"
        case "popular":
            path = p == 1 ? "/list/view.html" : "/list/view_p\(p).html"
        default:
            path = p == 1 ? "/list/\(category)/" : "/list/\(category)/index_p\(p).html"
        }

        let (html, activeBase) = try await requestHTML(
            configuredBaseURL: configuredBaseURL,
            pathOrURL: path,
            referer: nil
        )
        return try Self.parseMangaListHTML(
            html: html,
            baseURL: activeBase,
            sourceID: sourceID,
            currentPage: p
        )
    }

    private func fetchRawSearchPage(
        sourceID: String,
        configuredBaseURL: String,
        query: String,
        sort: MangaSearchSort,
        rawPage: Int
    ) async throws -> RawPageResult {
        let encoded = Self.encodeSearchKeyword(query)
        let p = max(1, rawPage)
        let orderCode = (sort == .popular || sort == .favorites) ? "_o1" : ""
        let pageSuffix = p == 1 ? "" : "_p\(p)"
        let path = "/s/\(encoded)\(orderCode)\(pageSuffix).html"

        let (html, activeBase) = try await requestHTML(
            configuredBaseURL: configuredBaseURL,
            pathOrURL: path,
            referer: nil
        )
        return try Self.parseMangaListHTML(
            html: html,
            baseURL: activeBase,
            sourceID: sourceID,
            currentPage: p
        )
    }

    // MARK: - Detail & Chapters (含 __VIEWSTATE 自动解锁)

    public func getDetail(
        sourceID: String,
        configuredBaseURL: String,
        manga: Manga
    ) async throws -> (manga: Manga, chapters: [MangaChapter]) {
        let cleanID = Self.extractComicID(from: manga.id) ?? manga.id
        let detailPath = "/comic/\(cleanID)/"
        let (html, activeBase) = try await requestHTML(
            configuredBaseURL: configuredBaseURL,
            pathOrURL: detailPath,
            referer: nil
        )
        return try Self.parseDetailHTML(
            html: html,
            baseURL: activeBase,
            sourceID: sourceID,
            comicID: cleanID,
            fallback: manga
        )
    }

    // MARK: - Chapter Pages

    public func getChapterPages(
        configuredBaseURL: String,
        chapter: MangaChapter
    ) async throws -> [MangaPage] {
        let cleanMangaID = Self.extractComicID(from: chapter.mangaID) ?? chapter.mangaID
        let chapterPath: String
        if chapter.id.hasPrefix("http://") || chapter.id.hasPrefix("https://") || chapter.id.hasPrefix("/") {
            chapterPath = chapter.id
        } else {
            chapterPath = "/comic/\(cleanMangaID)/\(chapter.id).html"
        }

        let (html, activeBase) = try await requestHTML(
            configuredBaseURL: configuredBaseURL,
            pathOrURL: chapterPath,
            referer: "\(activeRefererBase(configuredBaseURL))/comic/\(cleanMangaID)/"
        )

        guard let decoded = ManhuaguiDecoder.decodeChapterHTML(html) else {
            throw MangaSourceError.decodingFailed("漫画柜章节图片脚本解码失败")
        }

        let preferredHost = await OnlineEndpointStore.shared.healthyImageDomain(for: "hamreus")
            ?? ManhuaguiChapterData.defaultImageHost
        let urls = decoded.buildImageURLs(preferredHost: preferredHost)
        guard !urls.isEmpty else {
            throw MangaSourceError.decodingFailed("漫画柜章节未包含图片文件")
        }

        let pageHeaders: [String: String] = [
            "User-Agent": Self.defaultUserAgent,
            "Referer": "\(activeBase)/",
        ]
        return urls.enumerated().map { idx, url in
            MangaPage(index: idx, imageURL: url, headers: pageHeaders)
        }
    }

    private nonisolated func activeRefererBase(_ configuredBaseURL: String) -> String {
        OnlineEndpointStore.sanitizeBaseURL(configuredBaseURL) ?? Self.defaultBaseURL
    }

    // MARK: - Network Failover

    private func orderedBaseURLs(configuredBaseURL: String) async -> [String] {
        var bases: [String] = []
        func appendUnique(_ raw: String?) {
            guard let clean = OnlineEndpointStore.sanitizeBaseURL(raw), !bases.contains(clean) else { return }
            bases.append(clean)
        }
        appendUnique(configuredBaseURL)
        appendUnique(await OnlineEndpointStore.shared.currentManhuaguiBaseUrl())
        for fallback in Self.candidateBaseURLs {
            appendUnique(fallback)
        }
        return bases
    }

    private func requestHTML(
        configuredBaseURL: String,
        pathOrURL: String,
        referer: String?
    ) async throws -> (html: String, baseURL: String) {
        let candidates = await orderedBaseURLs(configuredBaseURL: configuredBaseURL)
        var lastError: Error = MangaSourceError.sourceNotFound

        let relativePath: String = {
            if let parsed = URL(string: pathOrURL), parsed.scheme != nil {
                var p = parsed.path
                if let q = parsed.query, !q.isEmpty { p += "?\(q)" }
                return p
            }
            return pathOrURL.hasPrefix("/") ? pathOrURL : "/\(pathOrURL)"
        }()

        for base in candidates {
            try Task.checkCancellation()
            guard let url = URL(string: base + relativePath) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 12
            req.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("zh-CN,zh;q=0.9,zh-TW;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue(referer ?? "\(base)/", forHTTPHeaderField: "Referer")
            // 附带漫画柜满 18 岁确认 Cookie，减少受限拦截页跳转
            req.setValue("isAdult=1", forHTTPHeaderField: "Cookie")

            do {
                let (data, response) = try await session.data(for: req)
                try Task.checkCancellation()
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw MangaSourceError.httpError(http.statusCode)
                }
                guard let html = String(data: data, encoding: .utf8)
                        ?? String(data: data, encoding: .isoLatin1),
                      !html.isEmpty else {
                    throw MangaSourceError.decodingFailed("漫画柜返回空网页")
                }
                await OnlineEndpointStore.shared.updateManhuaguiBaseUrl(base)
                return (html, base)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    // MARK: - HTML Parsing

    private static func parseMangaListHTML(
        html: String,
        baseURL: String,
        sourceID: String,
        currentPage: Int
    ) throws -> RawPageResult {
        let doc = try SwiftSoup.parse(html, baseURL)

        // 若搜索词唯一命中并直接 302 跳转到了漫画详情页，智能兼容为单条结果返回
        if let canonicalHref = try? doc.select("link[rel=canonical]").first()?.attr("href"),
           let directID = extractComicID(from: canonicalHref),
           (try? doc.select(".book-title h1").first()) != nil {
            let fallback = Manga(id: directID, sourceID: sourceID, title: "")
            let (singleManga, _) = try parseDetailHTML(
                html: html,
                baseURL: baseURL,
                sourceID: sourceID,
                comicID: directID,
                fallback: fallback
            )
            if !singleManga.title.isEmpty {
                return RawPageResult(items: [singleManga], hasMore: false, totalItems: 1)
            }
        }

        let elements = try doc.select("#contList > li, .book-list > li, .book-result > ul > li, .latest-list > ul > li")
        var items: [Manga] = []
        var seenIDs: Set<String> = []

        for li in elements.array() {
            let linkEl = (try? li.select("a.bcover, p.ell > a, dt > a, a[href*=/comic/]").first()) ?? nil
            guard let linkEl else { continue }
            let href = (try? linkEl.attr("href")) ?? ""
            guard let comicID = extractComicID(from: href), !seenIDs.contains(comicID) else {
                continue
            }

            let rawTitle = firstNonEmpty(
                try? li.select("p.ell a").first()?.attr("title"),
                try? li.select("p.ell a").first()?.text(),
                try? li.select("dt a").first()?.attr("title"),
                try? li.select("dt a").first()?.text(),
                try? linkEl.attr("title")
            )
            guard let title = rawTitle, !title.isEmpty else { continue }

            let imgEl = try? li.select("img").first()
            let rawCover = firstNonEmpty(
                try? imgEl?.attr("data-src"),
                try? imgEl?.attr("src")
            ) ?? ""
            let coverURL = normalizeImageOrLink(rawCover, baseURL: baseURL)

            let author = firstNonEmpty(
                try? li.select("a[href^=/author/]").first()?.text()
            ) ?? ""

            let latestBadge = firstNonEmpty(
                try? li.select("span.tt").first()?.text(),
                try? li.select(".status a.blue").first()?.text()
            )
            let statusFlag = (try? li.select(".status, span.sl, span.fd").text()) ?? ""
            let isFinished = statusFlag.contains("完结") || statusFlag.contains("完結") || (try? li.select("span.finish").first()) != nil

            let statusText: String
            if isFinished {
                statusText = "已完结"
            } else if let latestBadge, !latestBadge.isEmpty {
                let cleaned = latestBadge
                    .replacingOccurrences(of: "更新至", with: "")
                    .replacingOccurrences(of: "共", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                statusText = cleaned.isEmpty ? "连载中" : "连载中 · \(cleaned)"
            } else {
                statusText = "连载中"
            }

            var tags: [String] = []
            if let tagLinks = try? li.select("dd.tags a[href*=/list/]") {
                for a in tagLinks.array() {
                    if let t = (try? a.text())?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !t.isEmpty,
                       t.count <= 8,
                       !tags.contains(t) {
                        if t.contains("韩国") || t.contains("韓國") {
                            tags.append("韩漫")
                        } else {
                            tags.append(t)
                        }
                    }
                }
            }

            seenIDs.insert(comicID)
            items.append(
                Manga(
                    id: comicID,
                    sourceID: sourceID,
                    title: title,
                    author: author,
                    coverURL: coverURL,
                    coverHeaders: imageRefererHeaders,
                    summary: "",
                    tags: tags,
                    statusText: statusText
                )
            )
        }

        // 解析总条数与是否有下一页
        var totalItems: Int?
        if let pagerText = try? doc.select(".result-count, .pager-cont").text(), !pagerText.isEmpty {
            let nsRange = NSRange(pagerText.startIndex..<pagerText.endIndex, in: pagerText)
            if let m = totalCountRegex.firstMatch(in: pagerText, options: [], range: nsRange),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: pagerText) {
                totalItems = Int(pagerText[r])
            }
        }

        var maxLinkedPage = currentPage
        if let pagerLinks = try? doc.select(".pager a[href]") {
            for a in pagerLinks.array() {
                if let href = try? a.attr("href") {
                    let nsRange = NSRange(href.startIndex..<href.endIndex, in: href)
                    if let m = pageNumberRegex.firstMatch(in: href, options: [], range: nsRange),
                       m.numberOfRanges >= 2,
                       let r = Range(m.range(at: 1), in: href),
                       let pNum = Int(href[r]) {
                        maxLinkedPage = max(maxLinkedPage, pNum)
                    }
                }
            }
        }
        let hasMore = !items.isEmpty && (maxLinkedPage > currentPage)
        return RawPageResult(items: items, hasMore: hasMore, totalItems: totalItems)
    }

    private static func parseDetailHTML(
        html: String,
        baseURL: String,
        sourceID: String,
        comicID: String,
        fallback: Manga
    ) throws -> (manga: Manga, chapters: [MangaChapter]) {
        let doc = try SwiftSoup.parse(html, baseURL)

        let title = firstNonEmpty(
            try? doc.select(".book-title h1").first()?.text()
        ) ?? fallback.title

        let rawCover = firstNonEmpty(
            try? doc.select(".hcover img").first()?.attr("src"),
            try? doc.select(".hcover img").first()?.attr("data-src")
        )
        let coverURL = rawCover.map { normalizeImageOrLink($0, baseURL: baseURL) } ?? fallback.coverURL

        var authors: [String] = []
        if let authorLinks = try? doc.select(".detail-list a[href^=/author/]") {
            for a in authorLinks.array() {
                if let name = (try? a.text())?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty,
                   !authors.contains(name) {
                    authors.append(name)
                }
            }
        }
        let resolvedAuthor = authors.isEmpty ? fallback.author : authors.joined(separator: "、")

        let summary = firstNonEmpty(
            try? doc.select("#intro-all").first()?.text(),
            try? doc.select("#intro-cut").first()?.text()
        ) ?? fallback.summary

        var tags: [String] = []
        if let detailTagLinks = try? doc.select(".detail-list a[href*=/list/]") {
            for a in detailTagLinks.array() {
                if let rawTag = (try? a.text())?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawTag.isEmpty,
                   rawTag != "全部",
                   !tags.contains(rawTag) {
                    if rawTag.contains("韩国") || rawTag.contains("韓國") {
                        if !tags.contains("韩漫") { tags.append("韩漫") }
                    } else if rawTag.contains("日本") {
                        if !tags.contains("日漫") { tags.append("日漫") }
                    } else {
                        tags.append(rawTag)
                    }
                }
            }
        }
        if tags.isEmpty { tags = fallback.tags }

        let statusBlockText = (try? doc.select(".detail-list li.status").text()) ?? ""
        let statusText: String
        if statusBlockText.contains("已完结") || statusBlockText.contains("已完結") {
            statusText = "已完结"
        } else if !fallback.statusText.isEmpty {
            statusText = fallback.statusText
        } else {
            statusText = "连载中"
        }

        // 1. 优先尝试提取页面明文目录；2. 若存在 #__VIEWSTATE 压缩隐藏目录则自动解压合并解锁
        var chapterRootDoc: Document = doc
        let hasVisibleLinks = !((try? doc.select(".chapter-list li a").array().isEmpty) ?? true)
        if !hasVisibleLinks,
           let viewStateValue = try? doc.select("#__VIEWSTATE").first()?.attr("value"),
           !viewStateValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let unlockedHTML = ManhuaguiDecoder.decompressFromBase64(viewStateValue.trimmingCharacters(in: .whitespacesAndNewlines)),
           !unlockedHTML.isEmpty,
           let fragmentDoc = try? SwiftSoup.parse(unlockedHTML, baseURL) {
            chapterRootDoc = fragmentDoc
        }

        let chapters = extractChapters(from: chapterRootDoc, comicID: comicID)

        let updatedManga = Manga(
            id: comicID,
            sourceID: sourceID,
            title: title,
            author: resolvedAuthor,
            coverURL: coverURL,
            coverHeaders: imageRefererHeaders,
            summary: summary,
            tags: tags,
            statusText: statusText
        )
        return (updatedManga, chapters)
    }

    private static func extractChapters(from root: Document, comicID: String) -> [MangaChapter] {
        // 漫画柜章节结构：每个 h4（如「单话」「单行本」「番外篇」）后跟一个 .chapter-list，
        // .chapter-list 内可能有多个 ul（按每 100 话分 Tab），且每个 ul 内部的 li 为倒序（最新在前），而多个 ul 之间为从后往前或从前往后。
        // 收集所有分组并统一按自然正序还原（第 1 话在前，最新话在后）。
        var parsedChapters: [MangaChapter] = []
        var seenChapterIDs: Set<String> = []

        let chapterLists = (try? root.select(".chapter-list"))?.array() ?? []
        let headings = (try? root.select("h4"))?.array() ?? []
        let multiGroup = chapterLists.count > 1

        for (groupIdx, listEl) in chapterLists.enumerated() {
            let groupTitle: String? = {
                guard multiGroup, groupIdx < headings.count else { return nil }
                let raw = (try? headings[groupIdx].text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if raw.isEmpty || raw == "单话" || raw == "單話" || raw == "连载" || raw == "連載" {
                    return nil
                }
                return raw
            }()

            let uls = (try? listEl.select("ul"))?.array() ?? []
            var groupEntries: [(id: String, title: String)] = []

            if !uls.isEmpty {
                // 漫画柜同一 .chapter-list 下：各 ul 分段从早到晚排列，但单个 ul 内部 li 从新到旧倒序排列
                for ul in uls {
                    let anchors = (try? ul.select("li a[href]"))?.array() ?? []
                    for a in anchors.reversed() {
                        if let entry = parseSingleChapterAnchor(a, groupTitle: groupTitle),
                           !seenChapterIDs.contains(entry.id) {
                            seenChapterIDs.insert(entry.id)
                            groupEntries.append(entry)
                        }
                    }
                }
            } else {
                let anchors = (try? listEl.select("li a[href]"))?.array() ?? []
                for a in anchors.reversed() {
                    if let entry = parseSingleChapterAnchor(a, groupTitle: groupTitle),
                       !seenChapterIDs.contains(entry.id) {
                        seenChapterIDs.insert(entry.id)
                        groupEntries.append(entry)
                    }
                }
            }

            for entry in groupEntries {
                let order = parsedChapters.count + 1
                parsedChapters.append(
                    MangaChapter(
                        id: entry.id,
                        mangaID: comicID,
                        title: entry.title,
                        number: Double(order)
                    )
                )
            }
        }

        return parsedChapters
    }

    private static func parseSingleChapterAnchor(
        _ anchor: Element,
        groupTitle: String?
    ) -> (id: String, title: String)? {
        guard let href = try? anchor.attr("href"), !href.isEmpty else { return nil }
        let chapterID: String
        let nsRange = NSRange(href.startIndex..<href.endIndex, in: href)
        if let m = chapterPathRegex.firstMatch(in: href, options: [], range: nsRange),
           m.numberOfRanges >= 3,
           let idRange = Range(m.range(at: 2), in: href) {
            chapterID = String(href[idRange])
        } else {
            chapterID = href
        }

        let rawTitle = firstNonEmpty(
            try? anchor.attr("title"),
            try? anchor.select("b").first()?.text(),
            try? anchor.text()
        )
        guard let cleanTitle = rawTitle, !cleanTitle.isEmpty else { return nil }

        let finalTitle: String
        if let groupTitle, !cleanTitle.contains(groupTitle) {
            finalTitle = "[\(groupTitle)] \(cleanTitle)"
        } else {
            finalTitle = cleanTitle
        }
        return (chapterID, finalTitle)
    }

    private static func extractComicID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) {
            return trimmed
        }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let m = comicIDRegex.firstMatch(in: trimmed, options: [], range: nsRange),
              m.numberOfRanges >= 2,
              let r = Range(m.range(at: 1), in: trimmed) else {
            return nil
        }
        return String(trimmed[r])
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        for item in candidates {
            if let trimmed = item?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func normalizeImageOrLink(_ raw: String, baseURL: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if trimmed.hasPrefix("/") {
            return baseURL + trimmed
        }
        return trimmed
    }

    private static func encodeSearchKeyword(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}
