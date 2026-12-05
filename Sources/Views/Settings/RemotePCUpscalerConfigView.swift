import SwiftUI

// MARK: - 全局超分引擎横向无截断胶囊选择器（适配 5 大引擎）

public struct UpscalerEngineSelectorBar: View {
    @Binding public var selection: ImageUpscalerModel
    public var darkOverlayStyle: Bool = false

    @Environment(\.appVisualTheme) private var visualTheme

    public init(selection: Binding<ImageUpscalerModel>, darkOverlayStyle: Bool = false) {
        self._selection = selection
        self.darkOverlayStyle = darkOverlayStyle
    }

    private var palette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ImageUpscalerModel.allCases) { item in
                    engineChip(item)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func engineChip(_ item: ImageUpscalerModel) -> some View {
        let isSelected = (selection == item)
        let accent: Color = item == .remotePC ? .green : (darkOverlayStyle ? .blue : palette.accent)
        let unselectedBg: Color = darkOverlayStyle ? Color.white.opacity(0.12) : palette.surfaceSubtle
        let unselectedText: Color = darkOverlayStyle ? Color.white.opacity(0.86) : palette.ink
        let selectedText: Color = (item == .remotePC || darkOverlayStyle) ? .white : palette.onAccent

        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                selection = item
            }
        } label: {
            HStack(spacing: 5) {
                if item == .remotePC {
                    Image(systemName: "desktopcomputer")
                        .font(.caption2.weight(.semibold))
                } else if item == .flagshipCoreML {
                    Image(systemName: "cpu")
                        .font(.caption2.weight(.semibold))
                }
                Text(item.displayName)
                    .font(.caption.weight(isSelected ? .bold : .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? selectedText : unselectedText)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? accent : unselectedBg)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(
                        isSelected ? accent.opacity(0.9) : (darkOverlayStyle ? Color.white.opacity(0.18) : palette.hairline.opacity(0.7)),
                        lineWidth: 0.8
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - PC 显卡算力控制台视图

public struct RemotePCUpscalerConfigView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appVisualTheme) private var visualTheme
    @EnvironmentObject private var store: AppStore

    @ObservedObject private var pcStore = RemotePCUpscalerStore.shared
    @ObservedObject private var webdavStore = WebDAVServerStore.shared

    public let isPresentedModally: Bool

    @State private var searchText: String = ""
    @State private var showServerEditor: Bool = false
    @State private var showPipelineOptions: Bool = true
    @State private var toastMessage: String? = nil

    public init(isPresentedModally: Bool = false) {
        self.isPresentedModally = isPresentedModally
    }

    private var palette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var filteredModels: [RemotePCModelDescriptor] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return pcStore.models }
        return pcStore.models.filter {
            $0.name.localizedCaseInsensitiveContains(kw)
                || $0.architecture.localizedCaseInsensitiveContains(kw)
                || $0.relPath.localizedCaseInsensitiveContains(kw)
        }
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerStatusCard
                webdavQuickLinkCard
                serverEndpointCard
                pipelineSettingsCard
                modelsSectionCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .compatTopScrollEdgeSoftEffect()
        .background(ArchivePageBackground())
        .navigationTitle("PC 显卡算力控制台")
        .navigationBarTitleDisplayMode(.inline)
        .compatNavigationBarHidden(false)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isPresentedModally {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task {
            if pcStore.endpoint.isConfigured && pcStore.healthStatus == nil {
                await pcStore.refreshHealthAndModels(rescan: false)
            }
        }
    }

    // MARK: - 1. 顶部显卡状态概览卡片

    private var headerStatusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: pcStore.healthStatus != nil ? "desktopcomputer.and.arrow.down" : "desktopcomputer")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(pcStore.healthStatus != nil ? .green : palette.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        (pcStore.healthStatus != nil ? Color.green : palette.accent).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(pcStore.healthStatus?.gpu ?? pcStore.endpoint.displayName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if let ms = pcStore.healthStatus?.latencyMs {
                            Text("\(ms)ms")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green, in: Capsule())
                        }
                    }

                    Text(statusSubtitleText)
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .lineLimit(2)
                }
                Spacer()
            }

            if let err = pcStore.lastErrorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task {
                        await pcStore.refreshHealthAndModels(rescan: true)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if pcStore.isRefreshing {
                            ProgressView()
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                        Text(pcStore.isRefreshing ? "检测中..." : "测试连接并刷新模型")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .foregroundStyle(palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(pcStore.isRefreshing)

                if store.upscalerConfig.model != .remotePC {
                    Button {
                        store.enableImageUpscaler = true
                        store.upscalerConfig.model = .remotePC
                        showToast("已切换全局超分引擎为「PC 显卡」")
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.fill")
                                .font(.caption.weight(.semibold))
                            Text("立即启用")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.green, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        Task {
                            await pcStore.releasePCVRAMCache()
                            showToast("已清理电脑显存常驻池")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "memorychip")
                                .font(.caption.weight(.semibold))
                            Text("释放显存")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(palette.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
    }

    private var statusSubtitleText: String {
        if let h = pcStore.healthStatus {
            let freeGB = String(format: "%.1f", Double(h.vramFreeMB) / 1024.0)
            let totalGB = String(format: "%.1f", Double(h.vramTotalMB) / 1024.0)
            let vram = h.vramTotalMB > 0 ? "显存 \(freeGB)/\(totalGB) GB 可用" : "CPU 模式"
            let davTag = h.davRootConfigured ? "WebDAV 硬盘直读已开启" : "原图直传模式"
            let routeTag = pcStore.isUsingPublicAddress ? " · 公网回退" : ""
            return "\(vram) · 已扫描 \(h.modelCount) 个模型 · \(davTag)\(routeTag)"
        }
        if !pcStore.endpoint.isConfigured {
            return "请在电脑运行 scripts/pc_upscaler/start_pc_upscaler.bat，然后填写局域网 IP 或一键从 WebDAV 导入。"
        }
        return "地址：\(pcStore.endpoint.summaryAddress) · 点击下方测试连接即可拉取 chaiNNer 模型库"
    }

    // MARK: - 2. 一键关联 WebDAV 电脑地址

    @ViewBuilder
    private var webdavQuickLinkCard: some View {
        if !webdavStore.servers.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "link.circle.fill")
                        .foregroundStyle(palette.accent)
                    Text("从已添加的 WebDAV 一键带出电脑主机")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(webdavStore.servers) { srv in
                            let isLinked = (pcStore.endpoint.linkedWebDAVServerID == srv.id)
                            Button {
                                pcStore.importFromWebDAVServer(srv, serverPort: 9090)
                                showToast("已导入 \(srv.name) 主机地址 (端口 9090)")
                                Task {
                                    await pcStore.refreshHealthAndModels(rescan: true)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isLinked ? "checkmark.circle.fill" : "server.rack")
                                        .font(.caption)
                                    Text("\(srv.name) (\(srv.host))")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    (isLinked ? palette.accent : Color.secondary.opacity(0.14)),
                                    in: Capsule()
                                )
                                .foregroundStyle(isLinked ? palette.onAccent : palette.ink)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(14)
            .themeCardPanel(defaultCornerRadius: 14)
        }
    }

    // MARK: - 3. 主机地址与公网穿透设置卡片

    private var serverEndpointCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showServerEditor.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: "network")
                        .foregroundStyle(palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("电脑服务端地址与鉴权")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        Text(pcStore.endpoint.summaryAddress)
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Image(systemName: showServerEditor ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }
            }
            .buttonStyle(.plain)

            if showServerEditor {
                Divider()

                HStack(spacing: 8) {
                    Picker("协议", selection: $pcStore.endpoint.scheme) {
                        Text("HTTP").tag("http")
                        Text("HTTPS").tag("https")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)

                    TextField("局域网 IP（如 192.168.1.100）", text: $pcStore.endpoint.host)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    TextField("端口", text: portBinding(
                        get: { pcStore.endpoint.port },
                        set: { pcStore.endpoint.port = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                    .frame(width: 68)
                }

                SecureField("访问密钥 Token（与电脑端设置一致，未设可留空）", text: $pcStore.endpoint.token)
                    .textFieldStyle(.roundedBorder)

                Toggle("内网不可达时自动切换公网/穿透地址", isOn: $pcStore.endpoint.hasPublicAddress)
                    .font(.caption.weight(.medium))

                if pcStore.endpoint.hasPublicAddress {
                    HStack(spacing: 8) {
                        Picker("协议", selection: $pcStore.endpoint.publicScheme) {
                            Text("HTTPS").tag("https")
                            Text("HTTP").tag("http")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 130)

                        TextField("公网域名 / Tailscale IP", text: $pcStore.endpoint.publicHost)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)

                        TextField("端口", text: portBinding(
                            get: { pcStore.endpoint.publicPort },
                            set: { pcStore.endpoint.publicPort = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .frame(width: 68)
                    }
                }
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
    }

    // MARK: - 4. 漫画微管线设置卡片

    private var pipelineSettingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showPipelineOptions.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(palette.accent)
                    Text("漫画超分流水线与保护选项")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Image(systemName: showPipelineOptions ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.muted)
                }
            }
            .buttonStyle(.plain)

            if showPipelineOptions {
                Divider()

                Toggle(isOn: $store.upscalerConfig.remotePC.autoRouteBW) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("黑白日漫 / 全彩自动双模型路由")
                            .font(.caption.weight(.semibold))
                        Text("检测到纯黑白网点页面时自动切换专精黑白模型，彩页/韩漫走主力模型")
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                }

                Toggle(isOn: $store.upscalerConfig.remotePC.inkEnhance) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("墨线压黑与灰底净白增强")
                            .font(.caption.weight(.semibold))
                        Text("温和消除老扫描图泛黄灰底，提升文字与网点锐度")
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("输出放大倍率")
                            .font(.caption.weight(.semibold))
                        Text(store.upscalerConfig.remotePC.outputScaleMode.subtitle)
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Picker("输出倍率", selection: $store.upscalerConfig.remotePC.outputScaleMode) {
                        ForEach(RemotePCOutputScaleMode.allCases) { mode in
                            Text(mode.shortName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                }

                HStack {
                    Text("回传图像编码")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Picker("回传格式", selection: $store.upscalerConfig.remotePC.outputFormat) {
                        ForEach(RemotePCOutputFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .pickerStyle(.menu)
                }

                HStack {
                    Text("最大输出边长防爆上限")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Picker("最长边上限", selection: $store.upscalerConfig.remotePC.maxOutputLongEdge) {
                        Text("3072 px (极省流)").tag(3072)
                        Text("4096 px (推荐视网膜)").tag(4096)
                        Text("5120 px (巨屏推荐)").tag(5120)
                        Text("6144 px (4x 高清)").tag(6144)
                        Text("8192 px (4x 满血原图)").tag(8192)
                    }
                    .pickerStyle(.menu)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("后台预超分页数")
                            .font(.caption.weight(.semibold))
                        Text("利用电脑空闲显卡提前接力超分后续页面并缓存至手机磁盘")
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Picker("预超分页数", selection: $store.upscalerConfig.remotePC.preloadAheadCount) {
                        ForEach(1...8, id: \.self) { count in
                            Text(count == 4 ? "4 页 (推荐)" : "\(count) 页").tag(count)
                        }
                    }
                    .pickerStyle(.menu)
                }

                HStack {
                    Text("电脑未开机或失联时")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Picker("离线回退", selection: $store.upscalerConfig.remotePC.offlineFallback) {
                        ForEach(RemotePCOfflineFallbackMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
    }

    // MARK: - 5. 电脑端 chaiNNer 模型库列表

    private var modelsSectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("电脑 chaiNNer 模型库（\(pcStore.models.count)）")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                if !store.upscalerConfig.remotePC.modelID.isEmpty {
                    Text("主力: \(RemotePCUpscalerRegistrySnapshot.shortDisplayName(for: store.upscalerConfig.remotePC.modelID))")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                }
            }

            if !pcStore.models.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.muted)
                    TextField("搜索模型名称、架构（如 MangaJaNai / PLKSR / DAT）", text: $searchText)
                        .font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if filteredModels.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.title2)
                        .foregroundStyle(palette.muted)
                    Text(pcStore.models.isEmpty ? "暂未获取到电脑模型列表" : "没有匹配的模型")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text("请在电脑启动服务端，并在浏览器 http://127.0.0.1:9090 填写 chaiNNer 模型文件夹路径后点击上方刷新。")
                        .font(.caption2)
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(filteredModels) { item in
                        modelRowCard(item)
                    }
                }
            }
        }
        .padding(14)
        .themeCardPanel(defaultCornerRadius: 14)
    }

    @ViewBuilder
    private func modelRowCard(_ item: RemotePCModelDescriptor) -> some View {
        let isMain = (store.upscalerConfig.remotePC.modelID == item.id || store.upscalerConfig.remotePC.modelID == item.name)
        let isBW = (store.upscalerConfig.remotePC.bwModelID == item.id || store.upscalerConfig.remotePC.bwModelID == item.name)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                        if item.loadedInVRAM {
                            Text("显存常驻")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green, in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        tagBadge(item.architecture)
                        tagBadge("\(item.scale)x")
                        tagBadge(String(format: "%.1f MB", item.sizeMB))
                        if item.isBWRecommended {
                            tagBadge("黑白推荐", tint: .indigo)
                        }
                    }
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    store.upscalerConfig.remotePC.modelID = item.id
                    store.upscalerConfig.model = .remotePC
                    store.enableImageUpscaler = true
                    showToast("已设为主力全彩模型：\(item.name)")
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isMain ? "checkmark.circle.fill" : "sparkles")
                        Text(isMain ? "当前主力模型" : "设为主力模型")
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(isMain ? palette.accent : palette.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(isMain ? palette.onAccent : palette.accent)
                }
                .buttonStyle(.plain)

                if store.upscalerConfig.remotePC.autoRouteBW {
                    Button {
                        if isBW {
                            store.upscalerConfig.remotePC.bwModelID = ""
                            showToast("已取消单独指定黑白模型")
                        } else {
                            store.upscalerConfig.remotePC.bwModelID = item.id
                            store.upscalerConfig.model = .remotePC
                            store.enableImageUpscaler = true
                            showToast("黑白页将自动路由：\(item.name)")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isBW ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                            Text(isBW ? "已设黑白专精" : "设为黑白专精")
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(isBW ? Color.indigo : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .foregroundStyle(isBW ? .white : palette.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(palette.surfaceSubtle.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke((isMain || isBW) ? palette.accent.opacity(0.55) : palette.hairline.opacity(0.6), lineWidth: 1)
        )
    }

    private func portBinding(get: @escaping () -> Int, set: @escaping (Int) -> Void) -> Binding<String> {
        Binding(
            get: { String(get()) },
            set: { raw in
                let digits = raw.filter(\.isNumber)
                if let val = Int(digits) {
                    set(min(max(val, 1), 65535))
                }
            }
        )
    }

    private func tagBadge(_ text: String, tint: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint ?? palette.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((tint ?? palette.muted).opacity(0.12), in: Capsule())
    }

    private func showToast(_ msg: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = msg
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            await MainActor.run {
                if self.toastMessage == msg {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.toastMessage = nil
                    }
                }
            }
        }
    }
}
