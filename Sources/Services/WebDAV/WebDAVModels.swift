import Foundation

// MARK: - WebDAV 服务器预设与配置模型

/// WebDAV 服务器快捷预设（一键填充端口、挂载路径与适用提示）
public enum WebDAVServerPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case chfsgui = "chfsgui"
    case alist = "alist"
    case nas = "nas"
    case standard = "standard"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chfsgui: return "chfsgui / CHFS"
        case .alist: return "AList / OpenList"
        case .nas: return "NAS（飞牛 / 群晖 / 极空间）"
        case .standard: return "标准 WebDAV"
        }
    }

    public var shortBadge: String {
        switch self {
        case .chfsgui: return "CHFS"
        case .alist: return "AList"
        case .nas: return "NAS"
        case .standard: return "DAV"
        }
    }

    public var defaultScheme: String {
        switch self {
        case .chfsgui, .alist, .nas: return "http"
        case .standard: return "https"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .chfsgui: return 90
        case .alist: return 5244
        case .nas: return 5005
        case .standard: return 443
        }
    }

    public var defaultBasePath: String {
        switch self {
        case .chfsgui: return "/webdav"
        case .alist: return "/dav"
        case .nas, .standard: return "/"
        }
    }

    public var defaultAppendSlash: Bool {
        switch self {
        case .chfsgui, .alist, .nas, .standard: return true
        }
    }

    public var helperTip: String {
        switch self {
        case .chfsgui:
            return "Windows 端开启 chfsgui 后默认端口为 90，挂载路径固定为 /webdav；若未设置访问规则，用户名与密码留空即可直接连接。"
        case .alist:
            return "AList / OpenList 的 WebDAV 默认路径为 /dav（端口通常 5244）；本客户端已内置 302 重定向缓存，翻页流畅不卡顿。"
        case .nas:
            return "群晖 HTTP 默认端口 5005（HTTPS 5006），飞牛 OS / 极空间请在 NAS 后台开启 WebDAV 并填写共享文件夹根路径。"
        case .standard:
            return "兼容 Nginx / Apache / Caddy / Nextcloud / 坚果云等标准 WebDAV 服务端。"
        }
    }
}

/// WebDAV 服务器连接配置
public struct WebDAVServerConfig: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var preset: WebDAVServerPreset
    public var scheme: String
    public var host: String
    public var port: Int
    public var basePath: String
    public var username: String
    public var password: String

    // 内网失败自动回退公网地址（对齐可达阅读器体验）
    public var hasPublicAddress: Bool
    public var publicScheme: String
    public var publicHost: String
    public var publicPort: Int
    public var publicBasePath: String

    // 高级兼容选项
    public var supportRangeRequest: Bool
    public var shouldAppendSlashAtFolderPathEnd: Bool
    public var ignoreCertificateErrors: Bool
    public var showInDiscover: Bool
    public var timeoutSeconds: TimeInterval
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        preset: WebDAVServerPreset = .chfsgui,
        scheme: String = "http",
        host: String,
        port: Int = 90,
        basePath: String = "/webdav",
        username: String = "",
        password: String = "",
        hasPublicAddress: Bool = false,
        publicScheme: String = "https",
        publicHost: String = "",
        publicPort: Int = 443,
        publicBasePath: String = "/webdav",
        supportRangeRequest: Bool = true,
        shouldAppendSlashAtFolderPathEnd: Bool = true,
        ignoreCertificateErrors: Bool = false,
        showInDiscover: Bool = true,
        timeoutSeconds: TimeInterval = 20,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.scheme = scheme
        self.host = host
        self.port = port
        self.basePath = Self.normalizeBasePath(basePath)
        self.username = username
        self.password = password
        self.hasPublicAddress = hasPublicAddress
        self.publicScheme = publicScheme
        self.publicHost = publicHost
        self.publicPort = publicPort
        self.publicBasePath = Self.normalizeBasePath(publicBasePath)
        self.supportRangeRequest = supportRangeRequest
        self.shouldAppendSlashAtFolderPathEnd = shouldAppendSlashAtFolderPathEnd
        self.ignoreCertificateErrors = ignoreCertificateErrors
        self.showInDiscover = showInDiscover
        self.timeoutSeconds = timeoutSeconds
        self.createdAt = createdAt
    }

    /// 在 AppStore.sources 中注册的图源 ID
    public var mangaSourceID: String {
        Self.mangaSourceID(for: id)
    }

    public static func mangaSourceID(for serverID: String) -> String {
        "webdav-\(serverID)"
    }

    public static func serverID(fromMangaSourceID sourceID: String) -> String? {
        guard sourceID.hasPrefix("webdav-") else { return nil }
        return String(sourceID.dropFirst("webdav-".count))
    }

    public static func normalizeBasePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "/" }
        if !s.hasPrefix("/") { s = "/" + s }
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    public static func cleanHostInput(_ raw: String, extractedScheme: inout String?, extractedPort: inout Int?, extractedPath: inout String?) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let h = url.host, trimmed.contains("://") {
            if let s = url.scheme?.lowercased(), s == "http" || s == "https" {
                extractedScheme = s
            }
            if let p = url.port {
                extractedPort = p
            }
            if !url.path.isEmpty && url.path != "/" {
                extractedPath = normalizeBasePath(url.path)
            }
            return h
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    public func endpointDescriptor(usePublic: Bool) -> WebDAVEndpoint {
        if usePublic, hasPublicAddress, !publicHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return WebDAVEndpoint(
                scheme: publicScheme,
                host: publicHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: publicPort,
                basePath: Self.normalizeBasePath(publicBasePath)
            )
        }
        return WebDAVEndpoint(
            scheme: scheme,
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: port,
            basePath: Self.normalizeBasePath(basePath)
        )
    }

    public var displayAddressSummary: String {
        let ep = endpointDescriptor(usePublic: false)
        return ep.displayURL
    }

    public var hasCredentials: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !password.isEmpty
    }
}

/// 单个 WebDAV 接入端点（主局域网或公网回退）
public struct WebDAVEndpoint: Equatable, Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int
    public let basePath: String

    public var isDefaultPort: Bool {
        (scheme.lowercased() == "http" && port == 80) || (scheme.lowercased() == "https" && port == 443)
    }

    public var displayURL: String {
        let portPart = isDefaultPort ? "" : ":\(port)"
        let pathPart = basePath == "/" ? "" : basePath
        return "\(scheme)://\(host)\(portPart)\(pathPart)"
    }

    /// 根据相对于服务器根路径的 `relativePath` 构造完整 URL
    /// `relativePath` 形如 `"/"`, `"/社团学姐"`, `"/社团学姐/001.png"`
    public func url(forRelativePath relativePath: String, isDirectory: Bool, appendSlashOnDir: Bool) -> URL? {
        var components = URLComponents()
        components.scheme = scheme.lowercased()
        components.host = host
        if !isDefaultPort && port > 0 {
            components.port = port
        }

        let cleanBase = basePath == "/" ? "" : basePath
        let cleanRel = Self.normalizeRelativePath(relativePath)
        var fullPath = cleanBase + (cleanRel == "/" ? "" : cleanRel)
        if fullPath.isEmpty {
            fullPath = "/"
        }
        if isDirectory && appendSlashOnDir && !fullPath.hasSuffix("/") {
            fullPath += "/"
        }
        components.path = fullPath
        return components.url
    }

    public static func normalizeRelativePath(_ raw: String) -> String {
        var path = raw.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty || path == "/" { return "/" }
        let parts = path.split(separator: "/").filter { !$0.isEmpty && $0 != "." }
        var resolved: [String] = []
        for p in parts {
            if p == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
            } else {
                resolved.append(String(p))
            }
        }
        path = "/" + resolved.joined(separator: "/")
        return path
    }
}

// MARK: - WebDAV 文件与目录项模型

/// WebDAV PROPFIND 返回的文件/目录条目
public struct WebDAVFileItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let href: String
    public let relativePath: String
    public let name: String
    public let size: Int64
    public let eTag: String
    public let isDirectory: Bool
    public let modifiedAt: Date?
    public let creationDate: Date?

    public init(
        href: String,
        relativePath: String,
        name: String,
        size: Int64,
        eTag: String = "",
        isDirectory: Bool,
        modifiedAt: Date? = nil,
        creationDate: Date? = nil
    ) {
        self.id = "\(isDirectory ? "d" : "f"):\(relativePath)"
        self.href = href
        self.relativePath = relativePath
        self.name = name
        self.size = size
        self.eTag = eTag
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
        self.creationDate = creationDate
    }

    public var fileExtension: String {
        guard !isDirectory else { return "" }
        return (name as NSString).pathExtension.lowercased()
    }

    public var isImageFile: Bool {
        guard !isDirectory else { return false }
        return Self.supportedImageExtensions.contains(fileExtension)
    }

    public var isStreamableZipArchive: Bool {
        guard !isDirectory else { return false }
        return fileExtension == "zip" || fileExtension == "cbz" || fileExtension == "epub"
    }

    public static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif", "avif"
    ]
}

// MARK: - WebDAV 漫画 / 章节描述符（编码进 Manga.id 与 MangaChapter.id）

public enum WebDAVMangaKind: String, Codable, Sendable {
    case imageFolder = "image_folder"
    case archiveFile = "archive_file"
    case volumeCollectionFolder = "volume_collection"
}

/// 存储在 `Manga.id` 中（`wdv1:<base64url>`），确保加入书架与阅读历史后随时可重建全部内容
public struct WebDAVMangaDescriptor: Codable, Equatable, Hashable, Sendable {
    public let serverID: String
    public let remotePath: String
    public let kind: WebDAVMangaKind
    public let size: Int64
    public let eTag: String

    public init(
        serverID: String,
        remotePath: String,
        kind: WebDAVMangaKind,
        size: Int64 = 0,
        eTag: String = ""
    ) {
        self.serverID = serverID
        self.remotePath = WebDAVEndpoint.normalizeRelativePath(remotePath)
        self.kind = kind
        self.size = size
        self.eTag = eTag
    }

    public func encodedID() -> String {
        guard let data = try? JSONEncoder().encode(self) else {
            return "wdv1_raw::\(serverID)::\(remotePath)"
        }
        return "wdv1:" + Self.base64URLEncode(data)
    }

    public static func decode(from mangaID: String) -> WebDAVMangaDescriptor? {
        guard mangaID.hasPrefix("wdv1:") else { return nil }
        let payload = String(mangaID.dropFirst("wdv1:".count))
        guard let data = base64URLDecode(payload) else { return nil }
        return try? JSONDecoder().decode(WebDAVMangaDescriptor.self, from: data)
    }

    fileprivate static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    fileprivate static func base64URLDecode(_ raw: String) -> Data? {
        var s = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 {
            s += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: s)
    }
}

public enum WebDAVChapterKind: String, Codable, Sendable {
    case remoteFolderImages = "folder_images"
    case remoteArchiveSection = "archive_section"
    case remoteWholeArchive = "whole_archive"
}

/// 存储在 `MangaChapter.id` 中（`wch1:<base64url>`），精确记录单话来源
public struct WebDAVChapterDescriptor: Codable, Equatable, Hashable, Sendable {
    public let kind: WebDAVChapterKind
    public let serverID: String
    public let remotePath: String
    public let subFolderInArchive: String?
    public let size: Int64
    public let eTag: String

    public init(
        kind: WebDAVChapterKind,
        serverID: String,
        remotePath: String,
        subFolderInArchive: String? = nil,
        size: Int64 = 0,
        eTag: String = ""
    ) {
        self.kind = kind
        self.serverID = serverID
        self.remotePath = WebDAVEndpoint.normalizeRelativePath(remotePath)
        self.subFolderInArchive = subFolderInArchive
        self.size = size
        self.eTag = eTag
    }

    public func encodedID() -> String {
        guard let data = try? JSONEncoder().encode(self) else {
            return "wch1_raw::\(serverID)::\(remotePath)"
        }
        return "wch1:" + WebDAVMangaDescriptor.base64URLEncode(data)
    }

    public static func decode(from chapterID: String) -> WebDAVChapterDescriptor? {
        guard chapterID.hasPrefix("wch1:") else { return nil }
        let payload = String(chapterID.dropFirst("wch1:".count))
        guard let data = WebDAVMangaDescriptor.base64URLDecode(payload) else { return nil }
        return try? JSONDecoder().decode(WebDAVChapterDescriptor.self, from: data)
    }
}

// MARK: - 自定义流式图片 URL 编解码器（供 OnlineImageLoader 无缝接管）

public struct WebDAVImageTarget: Equatable, Sendable {
    public let serverID: String
    public let remotePath: String
}

public struct WebDAVZipEntryTarget: Equatable, Sendable {
    public let serverID: String
    public let archivePath: String
    public let entry: LocalZipImageEntry
    public let archiveFileSize: UInt64
}

public enum WebDAVURLCodec {
    public static let imageScheme = "webdavimg"
    public static let zipScheme = "webdavzip"

    public static func isWebDAVURL(_ urlString: String) -> Bool {
        urlString.hasPrefix("\(imageScheme)://") || urlString.hasPrefix("\(zipScheme)://")
    }

    public static func imageURLString(serverID: String, remotePath: String) -> String {
        var components = URLComponents()
        components.scheme = imageScheme
        components.host = "v1"
        components.queryItems = [
            URLQueryItem(name: "s", value: serverID),
            URLQueryItem(name: "p", value: WebDAVEndpoint.normalizeRelativePath(remotePath)),
        ]
        return components.string ?? "\(imageScheme)://v1"
    }

    public static func zipEntryURLString(
        serverID: String,
        archivePath: String,
        entry: LocalZipImageEntry,
        archiveFileSize: UInt64
    ) -> String {
        var components = URLComponents()
        components.scheme = zipScheme
        components.host = "v1"
        components.queryItems = [
            URLQueryItem(name: "s", value: serverID),
            URLQueryItem(name: "p", value: WebDAVEndpoint.normalizeRelativePath(archivePath)),
            URLQueryItem(name: "e", value: entry.path),
            URLQueryItem(name: "m", value: String(entry.compressionMethod)),
            URLQueryItem(name: "c", value: String(entry.compressedSize)),
            URLQueryItem(name: "u", value: String(entry.uncompressedSize)),
            URLQueryItem(name: "o", value: String(entry.localHeaderOffset)),
            URLQueryItem(name: "sz", value: String(archiveFileSize)),
        ]
        return components.string ?? "\(zipScheme)://v1"
    }

    public static func parseImageURL(_ rawURL: String) -> WebDAVImageTarget? {
        guard rawURL.hasPrefix("\(imageScheme)://"),
              let components = URLComponents(string: rawURL),
              let items = components.queryItems else {
            return nil
        }
        var serverID: String?
        var remotePath: String?
        for item in items {
            if item.name == "s" { serverID = item.value }
            else if item.name == "p" { remotePath = item.value }
        }
        guard let serverID, !serverID.isEmpty,
              let remotePath, !remotePath.isEmpty else {
            return nil
        }
        return WebDAVImageTarget(
            serverID: serverID,
            remotePath: WebDAVEndpoint.normalizeRelativePath(remotePath)
        )
    }

    public static func parseZipEntryURL(_ rawURL: String) -> WebDAVZipEntryTarget? {
        guard rawURL.hasPrefix("\(zipScheme)://"),
              let components = URLComponents(string: rawURL),
              let items = components.queryItems else {
            return nil
        }
        var map: [String: String] = [:]
        for item in items {
            if let v = item.value {
                map[item.name] = v
            }
        }
        guard let serverID = map["s"], !serverID.isEmpty,
              let archivePath = map["p"], !archivePath.isEmpty,
              let entryPath = map["e"], !entryPath.isEmpty,
              let method = map["m"].flatMap(UInt16.init),
              let compSize = map["c"].flatMap(UInt64.init),
              let uncompSize = map["u"].flatMap(UInt64.init),
              let offset = map["o"].flatMap(UInt64.init),
              let archiveSize = map["sz"].flatMap(UInt64.init) else {
            return nil
        }
        let normalized = entryPath.replacingOccurrences(of: "\\", with: "/")
        let comps = normalized.split(separator: "/").map(String.init)
        let fileName = comps.last ?? normalized
        let folderName = comps.count >= 2 ? comps.dropLast().joined(separator: "/") : ""
        let entry = LocalZipImageEntry(
            path: normalized,
            folderName: folderName,
            fileName: fileName,
            compressionMethod: method,
            compressedSize: compSize,
            uncompressedSize: uncompSize,
            localHeaderOffset: offset
        )
        return WebDAVZipEntryTarget(
            serverID: serverID,
            archivePath: WebDAVEndpoint.normalizeRelativePath(archivePath),
            entry: entry,
            archiveFileSize: archiveSize
        )
    }
}

// MARK: - 连接诊断与错误定义

public struct WebDAVConnectionDiagnostic: Sendable {
    public let statusCode: Int
    public let itemCount: Int
    public let sampleNames: [String]
    public let usedPublicAddress: Bool
    public let supportsRange: Bool?
    public let rangeNote: String

    public init(
        statusCode: Int,
        itemCount: Int,
        sampleNames: [String],
        usedPublicAddress: Bool,
        supportsRange: Bool?,
        rangeNote: String
    ) {
        self.statusCode = statusCode
        self.itemCount = itemCount
        self.sampleNames = sampleNames
        self.usedPublicAddress = usedPublicAddress
        self.supportsRange = supportsRange
        self.rangeNote = rangeNote
    }
}

public enum WebDAVClientError: LocalizedError {
    case serverNotFound(String)
    case invalidAddress(String)
    case certificateUntrusted(host: String, underlyingMessage: String)
    case authenticationFailed
    case unexpectedStatusCode(expected: Int, actual: Int)
    case rangeNotSupported(detail: String)
    case rangeLengthMismatch(expected: Int, actual: Int)
    case invalidXMLResponse(String)
    case invalidArchive(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case let .serverNotFound(id):
            return "未找到对应 WebDAV 服务器配置（\(id)），可能已被删除"
        case let .invalidAddress(addr):
            return "WebDAV 服务器地址无效：\(addr)"
        case let .certificateUntrusted(host, _):
            return "HTTPS 证书验证失败（\(host)），可能使用了自签名证书"
        case .authenticationFailed:
            return "WebDAV 身份认证失败（HTTP 401/403），请检查用户名与密码"
        case let .unexpectedStatusCode(expected, actual):
            return "服务端响应异常：期望 HTTP \(expected)，实际返回 HTTP \(actual)"
        case let .rangeNotSupported(detail):
            return "服务器不支持 HTTP Range 流式读取：\(detail)"
        case let .rangeLengthMismatch(expected, actual):
            return "分段读取数据长度异常（期望 \(expected) 字节，实际收到 \(actual) 字节）"
        case let .invalidXMLResponse(detail):
            return "WebDAV 目录 XML 解析失败：\(detail)"
        case let .invalidArchive(detail):
            return "远端压缩包解析失败：\(detail)"
        case let .networkError(detail):
            return detail
        }
    }
}
