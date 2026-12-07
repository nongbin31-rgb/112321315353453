import CoreGraphics
import Foundation

// MARK: - 1. 核心引擎分类（ImageUpscalerModel）

/// 超分模型大类
public enum ImageUpscalerModel: String, Codable, CaseIterable, Identifiable {
    case anime4k = "anime4k"
    case anime4kCoreML = "anime4kCoreML"
    case waifu2x = "waifu2x"
    case flagshipCoreML = "flagshipCoreML"
    case remotePC = "remotePC"

    public var id: String { rawValue }

    /// 画质增强引擎显示名称
    public var displayName: String {
        switch self {
        case .anime4k: return "Anime4K"
        case .anime4kCoreML: return "Anime4K AI"
        case .waifu2x: return "Waifu2x"
        case .flagshipCoreML: return "旗舰 AI"
        case .remotePC: return "PC 显卡"
        }
    }

    public var descriptionText: String {
        switch self {
        case .anime4k:
            return "基于 Metal GPU 像素着色器管线，毫秒级实时渲染，极低功耗，支持超长条漫自动分条无缝拼接"
        case .anime4kCoreML:
            return "基于 Apple Neural Engine / CoreML 的轻量化 Anime4K 神经网络，支持 1x 修复、2x/4x 预设与 GAN 强锐化"
        case .waifu2x:
            return "基于 Apple Neural Engine / CoreML 深度卷积网络，印刷级 2x 无损放大与降噪"
        case .flagshipCoreML:
            return "支持按需下载的开源新一代旗舰模型（SPAN / MangaJaNai / Real-CUGAN / RealPLKSR / Anime6B），ANE 原生 FP16 加速"
        case .remotePC:
            return "将超分运算交给电脑 RTX 显卡（直接复用 chaiNNer 原生权重库），WebDAV 同机漫画 0 上传硬盘直读，满血运行 DAT2 / HAT / RealPLKSR"
        }
    }
    /// 统一生成阅读器超分进度胶囊文案（兼容端侧百分比、电脑推理中及电脑离线端侧替补）
    public static func formatProgressBadgeText(
        modelDisplayName: String,
        scaleFactor: Int,
        progress: String,
        compact: Bool
    ) -> String {
        let trimmed = progress.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return compact
                ? "\(modelDisplayName) 超分中"
                : "正在执行 \(modelDisplayName) \(scaleFactor)x 超分..."
        }
        if trimmed.hasPrefix("端侧替补") {
            return compact
                ? "电脑离线 · \(trimmed)"
                : "电脑离线，正在执行\(trimmed)..."
        }
        if !trimmed.contains("%") {
            return compact
                ? "\(modelDisplayName) · \(trimmed)"
                : "正在执行 \(modelDisplayName) \(scaleFactor)x · \(trimmed)"
        }
        return compact
            ? "\(modelDisplayName) 超分中 \(trimmed)"
            : "正在执行 \(modelDisplayName) \(scaleFactor)x 超分 \(trimmed)"
    }
}

// 保持向前兼容别名
public typealias UpscalerEngine = ImageUpscalerModel

// MARK: - 2. Waifu2x 10 组核心 2x 模型预设（100% 对齐原包 waifu2x.framework）

/// Waifu2x 官方 10 组 2x 超分模型（对应 .mlmodelc 目录名）
public enum Waifu2xModel: String, Codable, CaseIterable, Identifiable {
    // 漫画 / 二次元线稿模型
    case anime_scale2x               = "up_anime_scale2x_model"
    case anime_noise0_scale2x        = "up_anime_noise0_scale2x_model"
    case anime_noise1_scale2x        = "up_anime_noise1_scale2x_model"
    case anime_noise2_scale2x        = "up_anime_noise2_scale2x_model"
    case anime_noise3_scale2x        = "up_anime_noise3_scale2x_model"

    // 照片 / 写实全彩模型
    case photo_scale2x               = "up_photo_scale2x_model"
    case photo_noise0_scale2x        = "up_photo_noise0_scale2x_model"
    case photo_noise1_scale2x        = "up_photo_noise1_scale2x_model"
    case photo_noise2_scale2x        = "up_photo_noise2_scale2x_model"
    case photo_noise3_scale2x        = "up_photo_noise3_scale2x_model"

    public var id: String { rawValue }

    /// Waifu2x 模型本地化文案
    public var displayName: String {
        switch self {
        case .anime_scale2x:        return "漫画 - 放大 2 倍"
        case .anime_noise0_scale2x: return "漫画 - 放大 2 倍 - 降噪 0"
        case .anime_noise1_scale2x: return "漫画 - 放大 2 倍 - 降噪 1 (推荐)"
        case .anime_noise2_scale2x: return "漫画 - 放大 2 倍 - 降噪 2"
        case .anime_noise3_scale2x: return "漫画 - 放大 2 倍 - 降噪 3"
        case .photo_scale2x:        return "照片 - 放大 2 倍"
        case .photo_noise0_scale2x: return "照片 - 放大 2 倍 - 降噪 0"
        case .photo_noise1_scale2x: return "照片 - 放大 2 倍 - 降噪 1"
        case .photo_noise2_scale2x: return "照片 - 放大 2 倍 - 降噪 2"
        case .photo_noise3_scale2x: return "照片 - 放大 2 倍 - 降噪 3"
        }
    }

    /// 模型对应的 .mlmodelc 资源文件名
    public var modelBundleName: String {
        "\(rawValue).mlmodelc"
    }

    public var isAnime: Bool {
        rawValue.contains("anime")
    }

    public var noiseLevel: Int {
        if rawValue.contains("noise0") { return 0 }
        if rawValue.contains("noise1") { return 1 }
        if rawValue.contains("noise2") { return 2 }
        if rawValue.contains("noise3") { return 3 }
        return -1
    }
}

public typealias Waifu2xModelPreset = Waifu2xModel

// MARK: - 3. Anime4K 6 大预设与 GLSL 组合（100% 对齐原版 Anime4kConfig）

/// Anime4K 官方 6 大经典管线预设
public enum Anime4kPreset: String, Codable, CaseIterable, Identifiable {
    case AAFast = "AAFast"
    case BBFast = "BBFast"
    case CAFast = "CAFast"
    case AAHQ   = "AAHQ"
    case BBHQ   = "BBHQ"
    case CAHQ   = "CAHQ"

    public var id: String { rawValue }

    /// Anime4K 模型本地化文案
    public var displayName: String {
        switch self {
        case .AAFast: return "A + A (超分辨率 + 超分辨率)"
        case .BBFast: return "B + B (软线条超分 + 超分辨率)"
        case .CAFast: return "C + A (降噪 + 超分辨率)"
        case .AAHQ:   return "A + A (超分辨率 + 超分辨率 + 高质量)"
        case .BBHQ:   return "B + B (软线条超分 + 超分辨率 + 高质量)"
        case .CAHQ:   return "C + A (降噪 + 超分辨率 + 高质量)"
        }
    }

    /// 严格对应原版二进制中逆向出的 16 组着色器串联流
    public var shaderSteps: [(subdir: String, name: String)] {
        switch self {
        case .AAFast:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Restore", "Anime4K_Restore_CNN_M.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_M.glsl"),
                ("Restore", "Anime4K_Restore_CNN_S.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_S.glsl"),
            ]
        case .BBFast:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Restore", "Anime4K_Restore_CNN_Soft_M.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_M.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Restore", "Anime4K_Restore_CNN_Soft_S.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_S.glsl"),
            ]
        case .CAFast:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Upscale+Denoise", "Anime4K_Upscale_Denoise_CNN_x2_M.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Restore", "Anime4K_Restore_CNN_S.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_S.glsl"),
            ]
        case .AAHQ:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Restore", "Anime4K_Restore_CNN_UL.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_UL.glsl"),
                ("Restore", "Anime4K_Restore_CNN_M.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_M.glsl"),
            ]
        case .BBHQ:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Restore", "Anime4K_Restore_CNN_Soft_UL.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_UL.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Restore", "Anime4K_Restore_CNN_Soft_M.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_M.glsl"),
            ]
        case .CAHQ:
            return [
                ("Restore", "Anime4K_Clamp_Highlights.glsl"),
                ("Upscale+Denoise", "Anime4K_Upscale_Denoise_CNN_x2_UL.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x2.glsl"),
                ("Upscale", "Anime4K_AutoDownscalePre_x4.glsl"),
                ("Restore", "Anime4K_Restore_CNN_M.glsl"),
                ("Upscale", "Anime4K_Upscale_CNN_x2_M.glsl"),
            ]
        }
    }
}

/// Anime4K 完整配置（对齐原版 Anime4kConfig 结构）
public struct Anime4kConfig: Codable, Equatable, Hashable {
    public var preset: Anime4kPreset
    public var thinLines: Bool
    public var darkenLines: Bool

    public init(
        preset: Anime4kPreset = .AAFast,
        thinLines: Bool = false,
        darkenLines: Bool = false
    ) {
        self.preset = preset
        self.thinLines = thinLines
        self.darkenLines = darkenLines
    }

    /// 实际参与编译的完整着色器链（基础预设 + 可选线稿滤镜）
    public var fullShaderSteps: [(subdir: String, name: String)] {
        var steps = preset.shaderSteps
        if thinLines {
            steps.append(("Experimental-Effects", "Anime4K_Thin_HQ.glsl"))
        }
        if darkenLines {
            steps.append(("Experimental-Effects", "Anime4K_Darken_HQ.glsl"))
        }
        return steps
    }

    public var cacheKey: String {
        "\(preset.rawValue)_t\(thinLines ? 1 : 0)_d\(darkenLines ? 1 : 0)"
    }
}

// MARK: - 3.5 Anime4K CoreML 神经网络模型预设（ANE 轻量化 1x/2x/3x/4x & GAN）

/// Anime4K CoreML 预编译神经网络模型（对应 Resources/Anime4K_CoreML/*.mlmodelc）
public enum Anime4kCoreMLModel: String, Codable, CaseIterable, Identifiable {
    // 2x 完整管线预设（与 GLSL 同款配方，运行于 ANE 神经网络）
    case perset2x_a_a_fast = "perset2x_a_a_fast"
    case perset2x_a_a_hq   = "perset2x_a_a_hq"
    case perset2x_b_b_fast = "perset2x_b_b_fast"
    case perset2x_b_b_hq   = "perset2x_b_b_hq"
    case perset2x_c_a_fast = "perset2x_c_a_fast"
    case perset2x_c_a_hq   = "perset2x_c_a_hq"

    // GAN 对抗生成强锐化超分（2x / 3x / 4x）
    case model_sr_m_gan    = "model_sr_m_gan"
    case model_sr_l_gan    = "model_sr_l_gan"
    case model_sr_vl_gan   = "model_sr_vl_gan"
    case model_sr_ul_gan   = "model_sr_ul_gan"
    case model_sr_uul_gan  = "model_sr_uul_gan"

    // 4x 一步到位超分预设（适合超低清扫描老漫）
    case perset4x_a_a_fast = "perset4x_a_a_fast"
    case perset4x_a_a_hq   = "perset4x_a_a_hq"
    case perset4x_b_b_fast = "perset4x_b_b_fast"
    case perset4x_b_b_hq   = "perset4x_b_b_hq"
    case perset4x_c_a_fast = "perset4x_c_a_fast"
    case perset4x_c_a_hq   = "perset4x_c_a_hq"

    // 2x 降噪超分 & 1x 原尺寸画质修复
    case model_sr_denoise_m    = "model_sr_denoise_m"
    case model_sr_denoise_ul   = "model_sr_denoise_ul"
    case model_restore_m       = "model_restore_m"
    case model_restore_ul      = "model_restore_ul"
    case model_restore_soft_ul = "model_restore_soft_ul"

    public var id: String { rawValue }

    /// 精确输出放大倍率（严格对齐模型 MIL 输出张量 128 / 256 / 384 / 512）
    public var scaleFactor: Int {
        switch self {
        case .model_restore_m, .model_restore_ul, .model_restore_soft_ul:
            return 1
        case .perset2x_a_a_fast, .perset2x_a_a_hq,
             .perset2x_b_b_fast, .perset2x_b_b_hq,
             .perset2x_c_a_fast, .perset2x_c_a_hq,
             .model_sr_m_gan,
             .model_sr_denoise_m, .model_sr_denoise_ul:
            return 2
        case .model_sr_l_gan, .model_sr_vl_gan:
            return 3
        case .model_sr_ul_gan, .model_sr_uul_gan,
             .perset4x_a_a_fast, .perset4x_a_a_hq,
             .perset4x_b_b_fast, .perset4x_b_b_hq,
             .perset4x_c_a_fast, .perset4x_c_a_hq:
            return 4
        }
    }

    public var displayName: String {
        switch self {
        case .perset2x_a_a_fast:     return "2x · A+A 高速 (推荐)"
        case .perset2x_a_a_hq:       return "2x · A+A 高质量"
        case .perset2x_b_b_fast:     return "2x · B+B 软线条高速"
        case .perset2x_b_b_hq:       return "2x · B+B 软线条高质量"
        case .perset2x_c_a_fast:     return "2x · C+A 降噪高速"
        case .perset2x_c_a_hq:       return "2x · C+A 降噪高质量"
        case .model_sr_m_gan:        return "GAN 2x · 均衡锐化 (M)"
        case .model_sr_l_gan:        return "GAN 3x · 高清锐化 (L)"
        case .model_sr_vl_gan:       return "GAN 3x · 超清锐化 (VL)"
        case .model_sr_ul_gan:       return "GAN 4x · 旗舰锐化 (UL)"
        case .model_sr_uul_gan:      return "GAN 4x · 终极锐化 (UUL)"
        case .perset4x_a_a_fast:     return "4x · A+A 高速"
        case .perset4x_a_a_hq:       return "4x · A+A 高质量"
        case .perset4x_b_b_fast:     return "4x · B+B 软线条高速"
        case .perset4x_b_b_hq:       return "4x · B+B 软线条高质量"
        case .perset4x_c_a_fast:     return "4x · C+A 降噪高速"
        case .perset4x_c_a_hq:       return "4x · C+A 降噪高质量"
        case .model_sr_denoise_m:    return "2x · 轻量降噪超分 (M)"
        case .model_sr_denoise_ul:   return "2x · 深度降噪超分 (UL)"
        case .model_restore_m:       return "1x · 原尺寸去糊修复 (M)"
        case .model_restore_ul:      return "1x · 原尺寸旗舰修复 (UL)"
        case .model_restore_soft_ul: return "1x · 原尺寸柔化修复 (Soft UL)"
        }
    }

    public var modelBundleName: String {
        "\(rawValue).mlmodelc"
    }
}

// MARK: - 3.6 新一代旗舰按需下载 CoreML 超分模型元数据（SPAN / MangaJaNai / Real-CUGAN / RealPLKSR / Anime6B）

public enum FlagshipUpscalerCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case color = "color"
    case mangaBW = "mangaBW"
    case flagship = "flagship"
    case restore4x = "restore4x"
    case general = "general"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .color:     return "全彩韩漫"
        case .mangaBW:   return "黑白网点"
        case .flagship:  return "CNN 旗舰"
        case .restore4x: return "4x 老图"
        case .general:   return "通用高速"
        case .custom:    return "本地导入"
        }
    }
}

/// 单个可按需下载或本地导入的旗舰 CoreML 模型描述
public struct FlagshipUpscalerModelDescriptor: Codable, Identifiable, Equatable, Hashable, Sendable {
    public static let defaultModelID = "span_illustration_v3_denoise"
    public static let defaultReleaseBaseURL = "https://github.com/nongbin31-rgb/112321315353453/releases/download/upscaler-models"
    public static let defaultManifestURLString = "\(defaultReleaseBaseURL)/manifest.json"

    public let id: String
    public let name: String
    public let shortName: String
    public let architecture: String
    public let category: FlagshipUpscalerCategory
    public let scale: Int
    public let tileSize: Int
    public let overlapMargin: Int
    public let inputName: String
    public let outputName: String
    public let packageFormat: String
    public let archiveFileName: String
    public let downloadURL: String
    public let sizeBytes: Int64
    public let sha256: String
    public let recommended: Bool
    public let badge: String
    public let summary: String
    public let license: String
    public let minIOSVersion: String
    public let isCustomImported: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, shortName, architecture, category, scale, tileSize, overlapMargin
        case inputName, outputName, packageFormat, archiveFileName, downloadURL
        case sizeBytes, sha256, recommended, badge, summary, license, minIOSVersion
        case isCustomImported
    }

    public init(
        id: String,
        name: String,
        shortName: String,
        architecture: String,
        category: FlagshipUpscalerCategory,
        scale: Int,
        tileSize: Int = 128,
        overlapMargin: Int = 8,
        inputName: String = "input",
        outputName: String = "output",
        packageFormat: String = "mlmodelc.zip",
        archiveFileName: String,
        downloadURL: String,
        sizeBytes: Int64 = 0,
        sha256: String = "",
        recommended: Bool = false,
        badge: String = "",
        summary: String = "",
        license: String = "Open Source",
        minIOSVersion: String = "15.0",
        isCustomImported: Bool = false
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.architecture = architecture
        self.category = category
        self.scale = max(1, min(scale, 4))
        self.tileSize = max(32, tileSize)
        self.overlapMargin = max(0, min(overlapMargin, tileSize / 4))
        self.inputName = inputName
        self.outputName = outputName
        self.packageFormat = packageFormat
        self.archiveFileName = archiveFileName
        self.downloadURL = downloadURL
        self.sizeBytes = max(0, sizeBytes)
        self.sha256 = sha256
        self.recommended = recommended
        self.badge = badge
        self.summary = summary
        self.license = license
        self.minIOSVersion = minIOSVersion
        self.isCustomImported = isCustomImported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        self.shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? name
        self.architecture = try c.decodeIfPresent(String.self, forKey: .architecture) ?? "CoreML"
        let rawCat = try c.decodeIfPresent(String.self, forKey: .category) ?? "general"
        self.category = FlagshipUpscalerCategory(rawValue: rawCat) ?? .general
        self.scale = max(1, min(try c.decodeIfPresent(Int.self, forKey: .scale) ?? 2, 4))
        let tile = max(32, try c.decodeIfPresent(Int.self, forKey: .tileSize) ?? 128)
        self.tileSize = tile
        self.overlapMargin = max(0, min(try c.decodeIfPresent(Int.self, forKey: .overlapMargin) ?? 8, tile / 4))
        self.inputName = try c.decodeIfPresent(String.self, forKey: .inputName) ?? "input"
        self.outputName = try c.decodeIfPresent(String.self, forKey: .outputName) ?? "output"
        self.packageFormat = try c.decodeIfPresent(String.self, forKey: .packageFormat) ?? "mlmodelc.zip"
        self.archiveFileName = try c.decodeIfPresent(String.self, forKey: .archiveFileName) ?? "\(id).mlmodelc.zip"
        self.downloadURL = try c.decodeIfPresent(String.self, forKey: .downloadURL) ?? ""
        self.sizeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0)
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        self.recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge) ?? ""
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.license = try c.decodeIfPresent(String.self, forKey: .license) ?? "Open Source"
        self.minIOSVersion = try c.decodeIfPresent(String.self, forKey: .minIOSVersion) ?? "15.0"
        self.isCustomImported = try c.decodeIfPresent(Bool.self, forKey: .isCustomImported) ?? false
    }

    public var formattedEstimatedSize: String {
        guard sizeBytes > 0 else { return "按需拉取" }
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        if mb < 1.0 {
            let kb = max(1, Int((Double(sizeBytes) / 1024.0).rounded()))
            return "\(kb) KB"
        }
        return String(format: "%.1f MB", mb)
    }

    /// 内置兜底目录（严格对齐云端模型工坊首批 9 款旗舰模型，离线亦可浏览介绍并一键拉取）
    public static let builtInCatalog: [FlagshipUpscalerModelDescriptor] = [
        FlagshipUpscalerModelDescriptor(
            id: "span_illustration_v3_denoise",
            name: "SPAN · 全彩插画 V3 去噪",
            shortName: "SPAN V3 去噪",
            architecture: "SPAN",
            category: .color,
            scale: 2,
            tileSize: 128,
            overlapMargin: 8,
            archiveFileName: "span_illustration_v3_denoise.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/span_illustration_v3_denoise.mlmodelc.zip",
            sizeBytes: 1_200_000,
            recommended: true,
            badge: "全彩推荐",
            summary: "IllustrationJaNai V3 SPAN 2x 去噪版，极速去除全彩韩漫/彩页压缩块与印刷网点，色彩通透无油画感。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "span_illustration_v3_detail",
            name: "SPAN · 全彩插画 V3 细节",
            shortName: "SPAN V3 细节",
            architecture: "SPAN",
            category: .color,
            scale: 2,
            tileSize: 128,
            overlapMargin: 8,
            archiveFileName: "span_illustration_v3_detail.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/span_illustration_v3_detail.mlmodelc.zip",
            sizeBytes: 1_200_000,
            recommended: false,
            badge: "细节保留",
            summary: "IllustrationJaNai V3 SPAN 2x 细节版，保留更多原画笔触、发丝与皮肤纹理，适合高画质彩漫与同人本。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "span_modern_anime_2x",
            name: "SPAN · 现代二次元高速 2x",
            shortName: "ModernSPAN 2x",
            architecture: "SPAN",
            category: .general,
            scale: 2,
            tileSize: 128,
            overlapMargin: 8,
            archiveFileName: "span_modern_anime_2x.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/span_modern_anime_2x.mlmodelc.zip",
            sizeBytes: 1_500_000,
            recommended: false,
            badge: "极速轻量",
            summary: "ModernSpanimationV1 2x SPAN，兼具极速 ANE 推理与利落二次元线稿锐度，适合日常高频翻页。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "mangajanai_bw_2x",
            name: "MangaJaNai · 黑白日漫网点 2x",
            shortName: "MangaJaNai 黑白",
            architecture: "ESRGAN",
            category: .mangaBW,
            scale: 2,
            tileSize: 128,
            overlapMargin: 12,
            archiveFileName: "mangajanai_bw_2x.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/mangajanai_bw_2x.mlmodelc.zip",
            sizeBytes: 31_000_000,
            recommended: true,
            badge: "黑白专精",
            summary: "黑白日漫专精 2x（1500p V1），智能修复压缩破损网点、消除摩尔纹并还原印刷级锐利墨线与汉字。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "realcugan_2x_conservative",
            name: "Real-CUGAN · 保守保画风 2x",
            shortName: "Real-CUGAN 保守",
            architecture: "Real-CUGAN",
            category: .color,
            scale: 2,
            tileSize: 128,
            overlapMargin: 16,
            archiveFileName: "realcugan_2x_conservative.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/realcugan_2x_conservative.mlmodelc.zip",
            sizeBytes: 4_800_000,
            recommended: true,
            badge: "高性价比",
            summary: "Bilibili Real-CUGAN 2x 保守档，Waifu2x 正统续作，去蚊噪与保留原画神韵极其均衡，几乎不乱脑补。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "realcugan_2x_denoise2x",
            name: "Real-CUGAN · 中强降噪 2x",
            shortName: "Real-CUGAN 降噪",
            architecture: "Real-CUGAN",
            category: .color,
            scale: 2,
            tileSize: 128,
            overlapMargin: 16,
            archiveFileName: "realcugan_2x_denoise2x.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/realcugan_2x_denoise2x.mlmodelc.zip",
            sizeBytes: 4_800_000,
            recommended: false,
            badge: "强去压图",
            summary: "Real-CUGAN 2x Denoise2x，专治高压缩 WebP/JPG 本子与老旧韩漫色块蚊噪，画面干净顺滑。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "realplksr_2x_soft",
            name: "RealPLKSR · AnimeSharpV2 柔润旗舰 2x",
            shortName: "PLKSR 柔润",
            architecture: "RealPLKSR",
            category: .flagship,
            scale: 2,
            tileSize: 128,
            overlapMargin: 16,
            archiveFileName: "realplksr_2x_soft.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/realplksr_2x_soft.mlmodelc.zip",
            sizeBytes: 14_500_000,
            recommended: true,
            badge: "CNN旗舰",
            summary: "新一代局部大核架构 RealPLKSR 2x（Soft 档），重度糊图洗图自然无塑料感，当前端侧 CNN 画质天花板。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "realplksr_2x_sharp",
            name: "RealPLKSR · AnimeSharpV2 锐利旗舰 2x",
            shortName: "PLKSR 锐利",
            architecture: "RealPLKSR",
            category: .flagship,
            scale: 2,
            tileSize: 128,
            overlapMargin: 16,
            archiveFileName: "realplksr_2x_sharp.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/realplksr_2x_sharp.mlmodelc.zip",
            sizeBytes: 14_500_000,
            recommended: false,
            badge: "极致锐度",
            summary: "新一代局部大核架构 RealPLKSR 2x（Sharp 档），线条极度利落清晰，适合偏糊条漫与精细分镜特写。"
        ),
        FlagshipUpscalerModelDescriptor(
            id: "realesrgan_4x_anime6b",
            name: "Real-ESRGAN · Anime6B 强力重建 4x",
            shortName: "Anime6B 4x",
            architecture: "Real-ESRGAN",
            category: .restore4x,
            scale: 4,
            tileSize: 128,
            overlapMargin: 8,
            archiveFileName: "realesrgan_4x_anime6b.mlmodelc.zip",
            downloadURL: "\(defaultReleaseBaseURL)/realesrgan_4x_anime6b.mlmodelc.zip",
            sizeBytes: 9_000_000,
            recommended: false,
            badge: "4x 老图救星",
            summary: "经典 Real-ESRGAN Anime6B 4x，专为 600~900px 早期低清模糊扫图打造，一步到位呈现矢量级清晰度。"
        ),
    ]
}

public struct FlagshipUpscalerManifest: Codable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: String
    public let releaseTag: String
    public let models: [FlagshipUpscalerModelDescriptor]
}

// MARK: - 3.7 远程 PC 显卡算力超分配置模型

public enum RemotePCOutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case webp = "webp"
    case jpeg = "jpeg"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "智能（内网 JPEG · 公网 WebP）"
        case .webp: return "WebP 高清高压缩"
        case .jpeg: return "JPEG 极速硬件解码"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "智能"
        case .webp: return "WebP"
        case .jpeg: return "JPEG"
        }
    }
}

public enum RemotePCOfflineFallbackMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case showOriginal = "showOriginal"
    case fallbackLocalEngine = "fallbackLocalEngine"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .showOriginal: return "显示原图并轻提示"
        case .fallbackLocalEngine: return "自动切回手机端轻量 AI"
        }
    }
}

/// PC 显卡输出放大倍率策略
public enum RemotePCOutputScaleMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case native = "native"
    case scale2xQuality = "2x_quality"
    case scale2xFast = "2x_fast"
    case scale1xRestore = "1x_restore"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .native: return "跟随模型原生"
        case .scale2xQuality: return "2x 画质 (超采样)"
        case .scale2xFast: return "2x 极速 (预缩加速)"
        case .scale1xRestore: return "1x 原尺寸修复"
        }
    }

    public var shortName: String {
        switch self {
        case .native: return "跟随模型"
        case .scale2xQuality: return "2x 画质"
        case .scale2xFast: return "2x 极速"
        case .scale1xRestore: return "1x 修复"
        }
    }

    public var subtitle: String {
        switch self {
        case .native:
            return "按模型原生倍率输出（2x 模型出 2x，4x 模型出 4x，受最大边长上限保护）"
        case .scale2xQuality:
            return "4x 模型满血重建后高质量缩回精确 2x：画质最锐利干净，手机体积仅 1/4"
        case .scale2xFast:
            return "4x 模型先预缩输入再放大，最终精确输出 2x：电脑耗时直降 3~4 倍"
        case .scale1xRestore:
            return "保持原图分辨率不放大，利用高阶模型专注去噪、去网点与文字锐化"
        }
    }
}

public struct RemotePCInferenceConfig: Codable, Equatable, Hashable, Sendable {
    /// 电脑端默认/全彩主力模型 ID（或模型名称）
    public var modelID: String
    /// 自动探测为黑白日漫页面时选用的专精模型 ID
    public var bwModelID: String
    /// 是否启用黑白/全彩页面自动双模型路由
    public var autoRouteBW: Bool
    /// 是否开启墨线压黑与泛黄去灰增强
    public var inkEnhance: Bool
    /// 回传图片编码格式（webp / jpeg）
    public var outputFormat: RemotePCOutputFormat
    /// 压缩质量（70 ~ 98）
    public var outputQuality: Int
    /// 回传最长边安全上限（防 4x 超出手机解码安全边界，默认 4096）
    public var maxOutputLongEdge: Int
    /// 电脑不可达时的降级策略
    public var offlineFallback: RemotePCOfflineFallbackMode
    /// PC 显卡后台顺序接力预超分页数（默认 4 页，范围 1...8）
    public var preloadAheadCount: Int
    /// 输出放大倍率策略（跟随模型 / 2x 画质 / 2x 极速 / 1x 原尺寸修复）
    public var outputScaleMode: RemotePCOutputScaleMode

    private enum CodingKeys: String, CodingKey {
        case modelID
        case bwModelID
        case autoRouteBW
        case inkEnhance
        case outputFormat
        case outputQuality
        case maxOutputLongEdge
        case offlineFallback
        case preloadAheadCount
        case outputScaleMode
    }

    public init(
        modelID: String = "",
        bwModelID: String = "",
        autoRouteBW: Bool = true,
        inkEnhance: Bool = false,
        outputFormat: RemotePCOutputFormat = .auto,
        outputQuality: Int = 90,
        maxOutputLongEdge: Int = 4096,
        offlineFallback: RemotePCOfflineFallbackMode = .fallbackLocalEngine,
        preloadAheadCount: Int = 4,
        outputScaleMode: RemotePCOutputScaleMode = .native
    ) {
        self.modelID = modelID
        self.bwModelID = bwModelID
        self.autoRouteBW = autoRouteBW
        self.inkEnhance = inkEnhance
        self.outputFormat = outputFormat
        self.outputQuality = min(max(outputQuality, 65), 100)
        self.maxOutputLongEdge = max(1600, maxOutputLongEdge)
        self.offlineFallback = offlineFallback
        self.preloadAheadCount = min(max(preloadAheadCount, 1), 8)
        self.outputScaleMode = outputScaleMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        self.bwModelID = try c.decodeIfPresent(String.self, forKey: .bwModelID) ?? ""
        self.autoRouteBW = try c.decodeIfPresent(Bool.self, forKey: .autoRouteBW) ?? true
        self.inkEnhance = try c.decodeIfPresent(Bool.self, forKey: .inkEnhance) ?? false
        self.outputFormat = try c.decodeIfPresent(RemotePCOutputFormat.self, forKey: .outputFormat) ?? .auto
        self.outputQuality = min(max(try c.decodeIfPresent(Int.self, forKey: .outputQuality) ?? 90, 65), 100)
        self.maxOutputLongEdge = max(1600, try c.decodeIfPresent(Int.self, forKey: .maxOutputLongEdge) ?? 4096)
        self.offlineFallback = try c.decodeIfPresent(RemotePCOfflineFallbackMode.self, forKey: .offlineFallback) ?? .fallbackLocalEngine
        self.preloadAheadCount = min(max(try c.decodeIfPresent(Int.self, forKey: .preloadAheadCount) ?? 4, 1), 8)
        self.outputScaleMode = try c.decodeIfPresent(RemotePCOutputScaleMode.self, forKey: .outputScaleMode) ?? .native
    }

    public var cacheSignature: String {
        let m = modelID.isEmpty ? "auto" : modelID
        let bw = (autoRouteBW && !bwModelID.isEmpty) ? bwModelID : "none"
        let scaleSuffix = outputScaleMode == .native ? "" : "_\(outputScaleMode.rawValue)"
        return "\(m)_\(bw)_\(inkEnhance ? 1 : 0)_\(outputFormat.rawValue)_\(outputQuality)_\(maxOutputLongEdge)\(scaleSuffix)"
    }
}

/// 智能跳过高清原图宽度阈值（原图宽度达标时自动跳过放大超分，省电省内存）
public enum UpscalerSmartSkipThreshold: Int, Codable, CaseIterable, Identifiable {
    case disabled = 0
    case width1600 = 1600
    case width2000 = 2000
    case width2400 = 2400

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .disabled:  return "关闭（全部执行）"
        case .width1600: return "宽 ≥ 1600px 自动跳过"
        case .width2000: return "宽 ≥ 2000px 自动跳过"
        case .width2400: return "宽 ≥ 2400px 自动跳过"
        }
    }
}

// MARK: - 4. 统一超分辨率全局/单本配置（对齐原版 ImageUpscalerConfig）

public struct ImageUpscalerConfig: Codable, Equatable, Hashable {
    /// 选用的超分引擎（Anime4K Metal / Anime4K CoreML / Waifu2x CoreML）
    public var model: ImageUpscalerModel
    /// Anime4K Metal 管线预设与微调参数
    public var anime4k: Anime4kConfig
    /// Anime4K CoreML 神经网络模型预设
    public var anime4kCoreML: Anime4kCoreMLModel
    /// Waifu2x 模型预设
    public var waifu2x: Waifu2xModel
    /// 旗舰按需下载 CoreML 模型 ID（对应 FlagshipUpscalerModelStore）
    public var flagshipModelID: String
    /// 远程 PC 显卡推理配置（对应 RemotePCUpscalerStore）
    public var remotePC: RemotePCInferenceConfig
    /// 是否解除超分尺寸限制（默认关闭：按输出总像素智能保护；开启后跳过软件尺寸拦截）
    public var bypassSizeLimit: Bool
    /// 智能跳过高清原图宽度阈值（0 表示关闭；非 0 时原图宽度 ≥ 阈值且放大倍率 > 1 则自动跳过超分）
    public var smartSkipMinWidth: Int

    /// 默认最大允许输入总像素（2x 引擎等价 800 万输入像素）
    public static let maxPixelCountThreshold: Int = 8_000_000

    /// 按设备物理内存自适应的安全输出总像素上限（兼顾 WindowServer IOSurface 显存，防 Jetsam 与重启）
    /// - 3GB 机型：16M 输出像素（≈ 64MB RGBA8）
    /// - 4GB 机型：24M 输出像素（≈ 96MB RGBA8）
    /// - 6GB+ 机型：32M 输出像素（≈ 128MB RGBA8）
    public static let maxOutputPixelCountThreshold: Int = {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024)
        if memGB >= 5.5 {
            return 32_000_000
        } else if memGB >= 3.5 {
            return 24_000_000
        } else {
            return 16_000_000
        }
    }()

    /// 即使开启「解除超分尺寸限制」也强制生效的硬件绝对天花板，杜绝撑爆系统合成器或整机重启
    public static let hardMaxOutputPixelCount: Int = {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024)
        return memGB >= 5.5 ? 48_000_000 : 32_000_000
    }()

    /// 任何引擎输出单边绝对上限（匹配 Apple GPU 2D 纹理与 CoreAnimation 硬件极限）
    public static let hardMaxOutputDimension: Int = 16384

    /// Anime4K / Metal 单次 2x 纹理输入单边硬件上限（超过安全瓦片阈值将自动启用重叠分块无缝拼接）
    public static let maxMetalInputDimension: Int = 8192

    /// Anime4K 官方进阶说明文档链接
    public static let anime4kTipURL: URL = URL(string: "https://github.com/bloc97/Anime4K/blob/master/md/GLSL_Instructions_Advanced.md")!

    private enum CodingKeys: String, CodingKey {
        case model
        case anime4k
        case anime4kCoreML
        case waifu2x
        case flagshipModelID
        case remotePC
        case bypassSizeLimit
        case smartSkipMinWidth
    }

    public init(
        model: ImageUpscalerModel = .anime4k,
        anime4k: Anime4kConfig = Anime4kConfig(),
        anime4kCoreML: Anime4kCoreMLModel = .perset2x_a_a_fast,
        waifu2x: Waifu2xModel = .anime_noise1_scale2x,
        flagshipModelID: String = FlagshipUpscalerModelDescriptor.defaultModelID,
        remotePC: RemotePCInferenceConfig = RemotePCInferenceConfig(),
        bypassSizeLimit: Bool = false,
        smartSkipMinWidth: Int = 0
    ) {
        self.model = model
        self.anime4k = anime4k
        self.anime4kCoreML = anime4kCoreML
        self.waifu2x = waifu2x
        self.flagshipModelID = flagshipModelID
        self.remotePC = remotePC
        self.bypassSizeLimit = bypassSizeLimit
        self.smartSkipMinWidth = smartSkipMinWidth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.model = try container.decodeIfPresent(ImageUpscalerModel.self, forKey: .model) ?? .anime4k
        self.anime4k = try container.decodeIfPresent(Anime4kConfig.self, forKey: .anime4k) ?? Anime4kConfig()
        self.anime4kCoreML = try container.decodeIfPresent(Anime4kCoreMLModel.self, forKey: .anime4kCoreML) ?? .perset2x_a_a_fast
        self.waifu2x = try container.decodeIfPresent(Waifu2xModel.self, forKey: .waifu2x) ?? .anime_noise1_scale2x
        self.flagshipModelID = try container.decodeIfPresent(String.self, forKey: .flagshipModelID) ?? FlagshipUpscalerModelDescriptor.defaultModelID
        self.remotePC = try container.decodeIfPresent(RemotePCInferenceConfig.self, forKey: .remotePC) ?? RemotePCInferenceConfig()
        self.bypassSizeLimit = try container.decodeIfPresent(Bool.self, forKey: .bypassSizeLimit) ?? false
        self.smartSkipMinWidth = try container.decodeIfPresent(Int.self, forKey: .smartSkipMinWidth) ?? 0
    }

    /// 当前所选引擎与模型的实际输出倍率（1x / 2x / 3x / 4x）
    public var outputScaleFactor: Int {
        switch model {
        case .anime4k:
            return 2
        case .anime4kCoreML:
            return anime4kCoreML.scaleFactor
        case .waifu2x:
            return 2
        case .flagshipCoreML:
            return FlagshipUpscalerModelRegistrySnapshot.scaleFactor(for: flagshipModelID)
        case .remotePC:
            switch remotePC.outputScaleMode {
            case .native:
                return RemotePCUpscalerRegistrySnapshot.scaleFactor(for: remotePC.modelID)
            case .scale2xQuality, .scale2xFast:
                return 2
            case .scale1xRestore:
                return 1
            }
        }
    }

    public var cacheKey: String {
        switch model {
        case .anime4k:
            return "a4k_\(anime4k.cacheKey)"
        case .anime4kCoreML:
            return "a4kml_\(anime4kCoreML.rawValue)"
        case .waifu2x:
            return "w2x_\(waifu2x.rawValue)"
        case .flagshipCoreML:
            return "flagship_\(flagshipModelID)"
        case .remotePC:
            return "rpc_\(remotePC.cacheSignature)"
        }
    }

    /// 视图重载标识（含尺寸限制与智能跳过阈值，切换时立即触发页面重新评估是否执行超分）
    public var reloadKey: String {
        "\(cacheKey)_b\(bypassSizeLimit ? 1 : 0)_s\(smartSkipMinWidth)"
    }

    public var summaryText: String {
        switch model {
        case .anime4k:
            var extras: [String] = []
            if anime4k.thinLines { extras.append("细化线条") }
            if anime4k.darkenLines { extras.append("线条加黑") }
            let suffix = extras.isEmpty ? "" : " + \(extras.joined(separator: " / "))"
            return "Anime4K · \(anime4k.preset.displayName)\(suffix)"
        case .anime4kCoreML:
            return "Anime4K AI · \(anime4kCoreML.displayName)"
        case .waifu2x:
            return "Waifu2x · \(waifu2x.displayName)"
        case .flagshipCoreML:
            let label = FlagshipUpscalerModelRegistrySnapshot.shortDisplayName(for: flagshipModelID)
            return "旗舰 AI · \(label)"
        case .remotePC:
            let label = RemotePCUpscalerRegistrySnapshot.shortDisplayName(for: remotePC.modelID)
            let scaleSuffix = remotePC.outputScaleMode == .native ? "" : " · \(remotePC.outputScaleMode.shortName)"
            return "PC 显卡 · \(label)\(scaleSuffix)"
        }
    }
}

// MARK: - 5. 超分推理性能评估模型

public struct UpscalePerformanceResult: Equatable {
    public let elapsedSeconds: Double
    public let originalSize: CGSize
    public let outputSize: CGSize
    public let isSkipped: Bool
    public let skipReason: String?

    public init(
        elapsedSeconds: Double,
        originalSize: CGSize,
        outputSize: CGSize,
        isSkipped: Bool = false,
        skipReason: String? = nil
    ) {
        self.elapsedSeconds = elapsedSeconds
        self.originalSize = originalSize
        self.outputSize = outputSize
        self.isSkipped = isSkipped
        self.skipReason = skipReason
    }

    /// 超分面板耗时与手势说明文案
    public var formattedText: String {
        let secStr = String(format: "%.3f", elapsedSeconds)
        return "运行时长：\(secStr)s，可放大查看细节，单击图像隐藏面板"
    }
}
