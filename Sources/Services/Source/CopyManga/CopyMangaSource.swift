import Foundation

/// 拷贝漫画在线图源适配器
public struct CopyMangaSource: MangaSourceProtocol {
    public let config: MangaSourceConfig

    public var exploreCategories: [MangaCategoryOption] {
        [
            MangaCategoryOption(id: "all", title: "全部"),
            MangaCategoryOption(id: "popular", title: "人气榜"),
            MangaCategoryOption(id: "korea", title: "韩漫"),
            MangaCategoryOption(id: "japan", title: "日漫"),
            MangaCategoryOption(id: "rexue", title: "热血"),
            MangaCategoryOption(id: "qihuan", title: "奇幻"),
            MangaCategoryOption(id: "maoxian", title: "冒险"),
            MangaCategoryOption(id: "aiqing", title: "恋爱"),
            MangaCategoryOption(id: "baihe", title: "百合"),
            MangaCategoryOption(id: "kehuan", title: "科幻"),
            MangaCategoryOption(id: "xuanyi", title: "悬疑"),
            MangaCategoryOption(id: "gaoxiao", title: "搞笑"),
            MangaCategoryOption(id: "zhiyu", title: "治愈"),
            MangaCategoryOption(id: "xiaoyuan", title: "校园"),
            MangaCategoryOption(id: "zhuansheng", title: "转生"),
            MangaCategoryOption(id: "finished", title: "已完结"),
        ]
    }

    public var supportedSearchSorts: [MangaSearchSort] {
        [.latest, .popular]
    }

    public init(config: MangaSourceConfig) {
        self.config = config
    }

    public func fetchPopular(page: Int) async throws -> [Manga] {
        try await fetchPopularPaged(category: "all", page: page).items
    }

    public func fetchPopular(category: String, page: Int) async throws -> [Manga] {
        try await fetchPopularPaged(category: category, page: page).items
    }

    public func fetchPopularPaged(page: Int) async throws -> MangaPagedResult {
        try await fetchPopularPaged(category: "all", page: page)
    }

    public func fetchPopularPaged(category: String, page: Int) async throws -> MangaPagedResult {
        try await CopyMangaClient.shared.getExplorePaged(
            sourceID: config.id,
            configuredBaseURL: config.baseURL,
            category: category,
            page: page
        )
    }

    public func search(query: String, page: Int) async throws -> [Manga] {
        try await search(query: query, sort: .latest, page: page)
    }

    public func search(query: String, sort: MangaSearchSort, page: Int) async throws -> [Manga] {
        try await CopyMangaClient.shared.search(
            sourceID: config.id,
            configuredBaseURL: config.baseURL,
            query: query,
            sort: sort,
            page: page
        )
    }

    public func fetchDetail(for manga: Manga) async throws -> (manga: Manga, chapters: [MangaChapter]) {
        try await CopyMangaClient.shared.getDetail(
            sourceID: config.id,
            configuredBaseURL: config.baseURL,
            manga: manga
        )
    }

    public func fetchChapters(for manga: Manga) async throws -> [MangaChapter] {
        let (_, chapters) = try await fetchDetail(for: manga)
        return chapters
    }

    public func fetchPages(for chapter: MangaChapter) async throws -> [MangaPage] {
        try await CopyMangaClient.shared.getChapterPages(
            configuredBaseURL: config.baseURL,
            chapter: chapter
        )
    }

    public func resetPaginationCache(scope: PaginationCacheScope) async {
        await CopyMangaClient.shared.resetPaginationCache(scope: scope)
    }
}
