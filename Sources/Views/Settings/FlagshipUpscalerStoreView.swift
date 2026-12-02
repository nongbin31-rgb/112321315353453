import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 本地模型文件选择器（兼容 .zip / .mlpackage / .mlmodel / .mlmodelc）

private struct FlagshipModelDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.zip, .data, .item]
        if let mlmodelType = UTType(filenameExtension: "mlmodel") {
            types.insert(mlmodelType, at: 0)
        }
        if let mlpackageType = UTType(filenameExtension: "mlpackage") {
            types.insert(mlpackageType, at: 0)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let first = urls.first else { return }
            onPick(first)
        }
    }
}

// MARK: - 旗舰 AI 超分模型商店与本地管理视图

public struct FlagshipUpscalerStoreView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var modelStore = FlagshipUpscalerModelStore.shared

    public let isPresentedModally: Bool

    private enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case color = "全彩韩漫"
        case mangaBW = "黑白网点"
        case flagship = "CNN 旗舰"
        case restore4x = "4x 老图"
        case installed = "已安装"

        var id: String { rawValue }
    }

    @State private var selectedTab: FilterTab = .all
    @State private var showMirrorSettings: Bool = false
    @State private var showLocalImporter: Bool = false
    @State private var isImportingLocal: Bool = false
    @State private var importAlertMessage: String? = nil
    @State private var confirmDeleteAll: Bool = false
    @State private var pendingDeleteModelID: String? = nil

    public init(isPresentedModally: Bool = false) {
        self.isPresentedModally = isPresentedModally
    }

    private var palette: ThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var filteredModels: [FlagshipUpscalerModelDescriptor] {
        switch selectedTab {
        case .all:
            return modelStore.catalog
        case .color:
            return modelStore.catalog.filter { $0.category == .color || $0.category == .general }
        case .mangaBW:
            return modelStore.catalog.filter { $0.category == .mangaBW }
        case .flagship:
            return modelStore.catalog.filter { $0.category == .flagship }
        case .restore4x:
            return modelStore.catalog.filter { $0.category == .restore4x }
        case .installed:
            return modelStore.catalog.filter { modelStore.isInstalled($0.id) }
        }
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summaryHeaderCard
                mirrorSettingsCard
                categoryFilterBar

                if let err = modelStore.manifestErrorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.subheadline)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("云端清单同步失败（已展示内置目录）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.ink)
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .themeCardPanel(defaultCornerRadius: 12)
                }

                if filteredModels.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: selectedTab == .installed ? "tray" : "sparkles")
                            .font(.system(size: 34))
                            .foregroundStyle(palette.muted)
                        Text(selectedTab == .installed ? "暂未下载任何旗舰模型" : "该分类下暂无模型")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        if selectedTab == .installed {
                            Text("切回「全部」一键按需下载 SPAN / MangaJaNai / Real-CUGAN / RealPLKSR，或点击上方导入本地 CoreML 模型。")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .themeCardPanel(defaultCornerRadius: 14)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredModels) { item in
                            modelCard(item)
                        }
                    }
                }

                if !modelStore.installedOrderedList.isEmpty {
                    Button(role: .destructive) {
                        confirmDeleteAll = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash")
                            Text("清理全部已下载旗舰模型（释放 \(modelStore.formattedTotalInstalledSize)）")
                                .font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .themeCardPanel(defaultCornerRadius: 12)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .compatTopScrollEdgeSoftEffect()
        .background(ArchivePageBackground())
        .navigationTitle("旗舰 AI 模型商店")
        .navigationBarTitleDisplayMode(.inline)
        .compatNavigationBarHidden(false)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isPresentedModally {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .sheet(isPresented: $showLocalImporter) {
            FlagshipModelDocumentPicker { url in
                Task {
                    isImportingLocal = true
                    defer { isImportingLocal = false }
                    do {
                        let rec = try await modelStore.importLocalModel(from: url)
                        activateModel(rec.descriptor)
                        importAlertMessage = "已成功导入并启用「\(rec.descriptor.name)」（\(rec.descriptor.scale)x，Tile \(rec.descriptor.tileSize)px）。"
                    } catch {
                        importAlertMessage = "导入失败：\(error.localizedDescription)"
                    }
                }
            }
        }
        .alert("模型导入提示", isPresented: Binding(
            get: { importAlertMessage != nil },
            set: { if !$0 { importAlertMessage = nil } }
        )) {
            Button("好的", role: .cancel) { importAlertMessage = nil }
        } message: {
            Text(importAlertMessage ?? "")
        }
        .alert("清理全部旗舰模型", isPresented: $confirmDeleteAll) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) {
                modelStore.deleteAllInstalledModels()
                if store.upscalerConfig.model == .flagshipCoreML {
                    store.upscalerConfig.model = .anime4kCoreML
                }
            }
        } message: {
            Text("将删除本地已下载与导入的 \(modelStore.installedOrderedList.count) 个旗舰 CoreML 模型，共释放 \(modelStore.formattedTotalInstalledSize)，后续可随时重新下载。")
        }
        .alert("删除模型", isPresented: Binding(
            get: { pendingDeleteModelID != nil },
            set: { if !$0 { pendingDeleteModelID = nil } }
        )) {
            Button("取消", role: .cancel) { pendingDeleteModelID = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeleteModelID {
                    modelStore.deleteInstalledModel(id)
                    if store.upscalerConfig.model == .flagshipCoreML && store.upscalerConfig.flagshipModelID == id {
                        if let nextInstalled = modelStore.installedOrderedList.first {
                            store.upscalerConfig.flagshipModelID = nextInstalled.descriptor.id
                        }
                    }
                }
                pendingDeleteModelID = nil
            }
        } message: {
            Text("确定删除本地模型「\(modelStore.descriptor(for: pendingDeleteModelID ?? "")?.name ?? "")」吗？删除后可随时重新下载。")
        }
        .task {
            if modelStore.lastManifestUpdatedAt == nil {
                await modelStore.refreshManifest()
            }
        }
    }

    // MARK: - 顶部概览与工具栏卡片

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "cpu.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("端侧 ANE 旗舰超分仓库")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.ink)
                    Text("已安装 \(modelStore.installedOrderedList.count) 个 · 占用 \(modelStore.formattedTotalInstalledSize)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.muted)
                }

                Spacer()

                if store.upscalerConfig.model == .flagshipCoreML && modelStore.isInstalled(store.upscalerConfig.flagshipModelID) {
                    Text("已启用")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.onAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(palette.accent, in: Capsule())
                }
            }

            Text("所有模型均为预编译 FP16 CoreML 格式，按需下载不占 IPA 体积。下载完成即刻通过 Apple Neural Engine 硬件加速，并共享全局显存与防烫保护。")
                .font(.caption)
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    Task { await modelStore.refreshManifest() }
                } label: {
                    HStack(spacing: 5) {
                        if modelStore.isRefreshingManifest {
                            ProgressView()
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                        Text(modelStore.isRefreshingManifest ? "同步中..." : "同步清单")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(palette.ink)
                    .themeChipBackground(isSelected: false)
                }
                .buttonStyle(.plain)
                .disabled(modelStore.isRefreshingManifest)

                Button {
                    showLocalImporter = true
                } label: {
                    HStack(spacing: 5) {
                        if isImportingLocal {
                            ProgressView()
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isImportingLocal ? "编译导入中..." : "导入本地模型")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(palette.ink)
                    .themeChipBackground(isSelected: false)
                }
                .buttonStyle(.plain)
                .disabled(isImportingLocal)
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
    }

    // MARK: - 下载源与国内镜像加速面板

    private var mirrorSettingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showMirrorSettings.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text("下载加速与清单源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text(currentMirrorSummary)
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                    Image(systemName: showMirrorSettings ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showMirrorSettings {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("GitHub 下载代理前缀（若直连较慢可一键切换）")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(FlagshipUpscalerModelStore.presetMirrorPrefixes, id: \.prefix) { preset in
                                let isActive = (modelStore.githubMirrorPrefix == preset.prefix)
                                Button {
                                    modelStore.githubMirrorPrefix = preset.prefix
                                } label: {
                                    Text(preset.title)
                                        .font(.caption2.weight(isActive ? .semibold : .regular))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .foregroundStyle(isActive ? palette.onAccent : palette.ink)
                                        .themeChipBackground(isSelected: isActive)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    TextField("自定义加速前缀（如 https://gh-proxy.com/）", text: $modelStore.githubMirrorPrefix)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .themeSearchBarContainer()

                    TextField("自定义 manifest.json 地址（留空使用官方 Release）", text: $modelStore.customManifestURL)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .themeSearchBarContainer()
                }
            }
        }
        .padding(12)
        .themeCardPanel(defaultCornerRadius: 12)
    }

    private var currentMirrorSummary: String {
        let prefix = modelStore.githubMirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.isEmpty { return "直连 GitHub" }
        return prefix
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: - 分类筛选条

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FilterTab.allCases) { tab in
                    let isSelected = (selectedTab == tab)
                    let title: String = {
                        if tab == .installed {
                            return "已安装 (\(modelStore.installedOrderedList.count))"
                        }
                        return tab.rawValue
                    }()
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedTab = tab
                        }
                    } label: {
                        Text(title)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(isSelected ? palette.onAccent : palette.ink)
                            .themeChipBackground(isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 单模型卡片

    private func modelCard(_ item: FlagshipUpscalerModelDescriptor) -> some View {
        let installed = modelStore.isInstalled(item.id)
        let isActive = installed
            && store.upscalerConfig.model == .flagshipCoreML
            && store.upscalerConfig.flagshipModelID == item.id
        let dlState = modelStore.state(for: item.id)
        let installedSizeText: String = {
            if let rec = modelStore.installedModels[item.id], rec.installedSizeBytes > 0 {
                let mb = Double(rec.installedSizeBytes) / (1024.0 * 1024.0)
                return String(format: "%.1f MB", mb)
            }
            return item.formattedEstimatedSize
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)

                        if !item.badge.isEmpty {
                            Text(item.badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(item.recommended ? palette.onAccent : palette.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    item.recommended ? palette.accent : palette.accent.opacity(0.14),
                                    in: Capsule()
                                )
                                .fixedSize()
                        }
                    }

                    HStack(spacing: 6) {
                        metaTag(item.architecture)
                        metaTag("\(item.scale)x")
                        metaTag(item.category.displayName)
                        metaTag(installedSizeText)
                    }
                }

                Spacer(minLength: 4)
            }

            if !item.summary.isEmpty {
                Text(item.summary)
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 下载状态或操作按钮行
            switch dlState {
            case let .downloading(progress, received, total):
                VStack(spacing: 6) {
                    ProgressView(value: progress)
                        .tint(palette.accent)
                    HStack {
                        let pct = Int((progress * 100).rounded())
                        let recMB = Double(received) / (1024.0 * 1024.0)
                        let totMB = Double(max(total, received)) / (1024.0 * 1024.0)
                        Text(String(format: "正在下载 %d%% (%.1f / %.1f MB)", pct, recMB, totMB))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.muted)
                        Spacer()
                        Button("取消") {
                            modelStore.cancelDownload(for: item.id)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    }
                }

            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("正在进行 SHA-256 完整性校验...")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }

            case .installing:
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8)
                    Text("正在解压安装预编译 CoreML 权重...")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }

            case let .failed(message):
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Spacer()
                        Button {
                            modelStore.startDownload(for: item)
                        } label: {
                            Label("重试下载", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .foregroundStyle(palette.onAccent)
                                .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

            case .idle:
                HStack(spacing: 8) {
                    if installed {
                        if isActive {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption.weight(.bold))
                                Text("当前已启用")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .themeChipBackground(isSelected: true, subtleSelection: true)
                        } else {
                            Button {
                                activateModel(item)
                            } label: {
                                Label("立即启用", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(palette.onAccent)
                                    .background(palette.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        Button {
                            pendingDeleteModelID = item.id
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .themeChipBackground(isSelected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除 \(item.name)")
                    } else {
                        Spacer()
                        Button {
                            modelStore.startDownload(for: item)
                        } label: {
                            Label("下载（\(item.formattedEstimatedSize)）", systemImage: "icloud.and.arrow.down")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .foregroundStyle(palette.onAccent)
                                .background(palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
        .overlay(
            RoundedRectangle(cornerRadius: palette.resolvedPanelRadius(defaultRadius: 14), style: .continuous)
                .stroke(isActive ? palette.accent.opacity(0.7) : Color.clear, lineWidth: 1.4)
        )
    }

    private func metaTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func activateModel(_ descriptor: FlagshipUpscalerModelDescriptor) {
        store.enableImageUpscaler = true
        store.upscalerConfig.model = .flagshipCoreML
        store.upscalerConfig.flagshipModelID = descriptor.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
