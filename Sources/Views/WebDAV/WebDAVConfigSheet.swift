import SwiftUI

/// WebDAV 服务器新增 / 编辑与连接测试弹窗（含 chfsgui 快捷预设、HTTP Range 能力实测、HTTPS 证书放行提示与公网回退配置）
public struct WebDAVConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appVisualTheme) private var visualTheme

    private let editingConfig: WebDAVServerConfig?
    private let onSaved: ((WebDAVServerConfig) -> Void)?

    @State private var preset: WebDAVServerPreset
    @State private var displayName: String
    @State private var scheme: String
    @State private var host: String
    @State private var portText: String
    @State private var portFieldTouched: Bool
    @State private var basePath: String
    @State private var username: String
    @State private var password: String
    @State private var showPassword = false

    // 高级选项
    @State private var showAdvancedOptions = false
    @State private var supportRangeRequest: Bool
    @State private var shouldAppendSlashAtFolderPathEnd: Bool
    @State private var ignoreCertificateErrors: Bool
    @State private var showInDiscover: Bool

    // 公网自动回退
    @State private var hasPublicAddress: Bool
    @State private var publicScheme: String
    @State private var publicHost: String
    @State private var publicPortText: String
    @State private var publicPortTouched: Bool
    @State private var publicBasePath: String

    // 连接测试状态
    @State private var isTesting = false
    @State private var testDiagnostic: WebDAVConnectionDiagnostic?
    @State private var errorMessage: String?
    @State private var certPromptHost: String?
    @State private var showingCertAlert = false

    public init(
        editingConfig: WebDAVServerConfig? = nil,
        defaultPreset: WebDAVServerPreset = .chfsgui,
        onSaved: ((WebDAVServerConfig) -> Void)? = nil
    ) {
        self.editingConfig = editingConfig
        self.onSaved = onSaved

        let initialPreset = editingConfig?.preset ?? defaultPreset
        _preset = State(initialValue: initialPreset)
        _displayName = State(initialValue: editingConfig?.name ?? "")
        _scheme = State(initialValue: editingConfig?.scheme ?? initialPreset.defaultScheme)
        _host = State(initialValue: editingConfig?.host ?? "")
        _portText = State(initialValue: String(editingConfig?.port ?? initialPreset.defaultPort))
        _portFieldTouched = State(initialValue: editingConfig != nil)
        _basePath = State(initialValue: editingConfig?.basePath ?? initialPreset.defaultBasePath)
        _username = State(initialValue: editingConfig?.username ?? "")
        _password = State(initialValue: editingConfig?.password ?? "")

        _supportRangeRequest = State(initialValue: editingConfig?.supportRangeRequest ?? true)
        _shouldAppendSlashAtFolderPathEnd = State(initialValue: editingConfig?.shouldAppendSlashAtFolderPathEnd ?? initialPreset.defaultAppendSlash)
        _ignoreCertificateErrors = State(initialValue: editingConfig?.ignoreCertificateErrors ?? false)
        _showInDiscover = State(initialValue: editingConfig?.showInDiscover ?? true)

        _hasPublicAddress = State(initialValue: editingConfig?.hasPublicAddress ?? false)
        _publicScheme = State(initialValue: editingConfig?.publicScheme ?? "https")
        _publicHost = State(initialValue: editingConfig?.publicHost ?? "")
        _publicPortText = State(initialValue: String(editingConfig?.publicPort ?? 443))
        _publicPortTouched = State(initialValue: editingConfig != nil && editingConfig?.hasPublicAddress == true)
        _publicBasePath = State(initialValue: editingConfig?.publicBasePath ?? initialPreset.defaultBasePath)
    }

    private var themePalette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var isHostValid: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        CompatNavigationContainer {
            Form {
                presetSection
                basicSection
                authSection
                advancedSection
                if let diagnostic = testDiagnostic {
                    diagnosticSection(diagnostic)
                }
                if let errorMessage {
                    errorSection(errorMessage)
                }
            }
            .compatScrollContentBackgroundHidden()
            .background(ArchivePageBackground())
            .navigationTitle(editingConfig == nil ? "连接 WebDAV 服务器" : "编辑 WebDAV 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isTesting)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await testAndSave(saveAfterTest: true) }
                    } label: {
                        if isTesting {
                            ProgressView()
                        } else {
                            Text("连接并保存")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(!isHostValid || isTesting)
                }
            }
            .alert(
                "HTTPS 证书验证失败",
                isPresented: $showingCertAlert
            ) {
                Button("取消", role: .cancel) {}
                Button("忽略证书并重试", role: .destructive) {
                    ignoreCertificateErrors = true
                    Task { await testAndSave(saveAfterTest: true) }
                }
            } message: {
                Text("服务器「\(certPromptHost ?? host)」使用了自签名或不受信任的 HTTPS 证书，是否忽略证书校验并继续连接？")
            }
        }
    }

    // MARK: - Sections

    private var presetSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(WebDAVServerPreset.allCases) { option in
                        let selected = preset == option
                        Button {
                            applyPreset(option)
                        } label: {
                            HStack(spacing: 5) {
                                Text(option.shortBadge)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(selected ? themePalette.onAccent.opacity(0.22) : themePalette.accentSoft)
                                    )
                                Text(option == .nas ? "NAS" : option.displayName)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? themePalette.onAccent : themePalette.ink)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .themeChipBackground(isSelected: selected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(themePalette.accent)
                    .padding(.top, 2)
                Text(preset.helperTip)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("服务器预设")
        }
        .themeListRowSurface(visualTheme)
    }

    private var basicSection: some View {
        Section {
            HStack {
                Text("显示名称")
                    .frame(width: 78, alignment: .leading)
                TextField(defaultDisplayNamePlaceholder, text: $displayName)
                    .multilineTextAlignment(.trailing)
            }

            Picker("协议", selection: $scheme) {
                Text("HTTP").tag("http")
                Text("HTTPS").tag("https")
            }
            .pickerStyle(.segmented)
            .onChange(of: scheme) { newScheme in
                if !portFieldTouched && preset != .chfsgui && preset != .alist {
                    portText = newScheme == "https" ? (preset == .nas ? "5006" : "443") : (preset == .nas ? "5005" : "80")
                }
            }

            HStack {
                Text("主机地址")
                    .frame(width: 78, alignment: .leading)
                TextField("例如 192.168.1.10 或完整 URL", text: $host)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .onChange(of: host) { newValue in
                        if newValue.contains("://") {
                            var s: String?
                            var p: Int?
                            var path: String?
                            let cleaned = WebDAVServerConfig.cleanHostInput(newValue, extractedScheme: &s, extractedPort: &p, extractedPath: &path)
                            if cleaned != newValue && !cleaned.isEmpty {
                                if let s { scheme = s }
                                if let p {
                                    portText = String(p)
                                    portFieldTouched = true
                                }
                                if let path { basePath = path }
                                host = cleaned
                            }
                        }
                    }
            }

            HStack {
                Text("端口")
                    .frame(width: 78, alignment: .leading)
                TextField(String(preset.defaultPort), text: Binding(
                    get: { portText },
                    set: {
                        portText = $0.filter(\.isNumber)
                        portFieldTouched = true
                    }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
            }

            HStack {
                Text("挂载路径")
                    .frame(width: 78, alignment: .leading)
                TextField(preset.defaultBasePath, text: $basePath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("基础连接信息")
        } footer: {
            let preview = buildDraftConfig().displayAddressSummary
            Text("实际连接地址：\(preview)")
                .font(.caption.monospaced())
        }
        .themeListRowSurface(visualTheme)
    }

    private var authSection: some View {
        Section {
            HStack {
                Text("用户名")
                    .frame(width: 78, alignment: .leading)
                TextField("匿名共享请留空", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("密码")
                    .frame(width: 78, alignment: .leading)
                Group {
                    if showPassword {
                        TextField("留空表示无密码", text: $password)
                    } else {
                        SecureField("留空表示无密码", text: $password)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)

                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("身份凭证（可选）")
        }
        .themeListRowSurface(visualTheme)
    }

    private var advancedSection: some View {
        Section {
            Toggle(isOn: $supportRangeRequest) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("支持流式阅读 (HTTP Range)")
                    Text("秒开数 GB 的 ZIP / CBZ 压缩包并按页读取，无需整包下载")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle(isOn: $showInDiscover) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同时展示在「发现」页图源栏")
                    Text("开启后可在发现页直接切换浏览，也可随时从设置进入完整目录树")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showAdvancedOptions.toggle()
                }
            } label: {
                HStack {
                    Text("更多高级选项")
                        .foregroundStyle(themePalette.ink)
                    Spacer()
                    Image(systemName: showAdvancedOptions ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            if showAdvancedOptions {
                Toggle(isOn: $shouldAppendSlashAtFolderPathEnd) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("目录请求末尾自动补 /")
                        Text("多数服务端（含 chfsgui / Nginx）建议开启")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("忽略 HTTPS 证书错误", isOn: $ignoreCertificateErrors)

                Toggle(isOn: $hasPublicAddress) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("此服务器拥有公网地址")
                        Text("内网连接失败时自动无感切换到公网地址")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if hasPublicAddress {
                    Picker("公网协议", selection: $publicScheme) {
                        Text("HTTP").tag("http")
                        Text("HTTPS").tag("https")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: publicScheme) { newScheme in
                        if !publicPortTouched {
                            publicPortText = newScheme == "https" ? "443" : "80"
                        }
                    }

                    HStack {
                        Text("公网地址")
                            .frame(width: 78, alignment: .leading)
                        TextField("域名或公网 IP", text: $publicHost)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }

                    HStack {
                        Text("公网端口")
                            .frame(width: 78, alignment: .leading)
                        TextField("443", text: Binding(
                            get: { publicPortText },
                            set: {
                                publicPortText = $0.filter(\.isNumber)
                                publicPortTouched = true
                            }
                        ))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                    }

                    HStack {
                        Text("公网路径")
                            .frame(width: 78, alignment: .leading)
                        TextField(basePath, text: $publicBasePath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                }
            }

            Button {
                Task { await testAndSave(saveAfterTest: false) }
            } label: {
                HStack {
                    Spacer()
                    if isTesting {
                        ProgressView()
                            .padding(.trailing, 6)
                    }
                    Label("仅测试连接 (PROPFIND + Range)", systemImage: "bolt.horizontal.circle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
            }
            .disabled(!isHostValid || isTesting)
        } header: {
            Text("流式能力与高级选项")
        }
        .themeListRowSurface(visualTheme)
    }

    private func diagnosticSection(_ diag: WebDAVConnectionDiagnostic) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("连接测试通过（HTTP \(diag.statusCode) Multi-Status）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                }

                Text("根目录已发现 \(diag.itemCount) 个条目" + (diag.sampleNames.isEmpty ? "" : "：\(diag.sampleNames.joined(separator: "、"))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    Image(systemName: diag.supportsRange == false ? "exclamationmark.triangle.fill" : "bolt.fill")
                        .font(.caption)
                        .foregroundStyle(diag.supportsRange == false ? .orange : .blue)
                    Text(diag.rangeNote)
                        .font(.caption)
                        .foregroundStyle(diag.supportsRange == false ? .orange : .secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("诊断结果")
        }
        .themeListRowSurface(visualTheme)
    }

    private func errorSection(_ msg: String) -> some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("连接失败")
        }
        .themeListRowSurface(visualTheme)
    }

    // MARK: - Helpers

    private var defaultDisplayNamePlaceholder: String {
        switch preset {
        case .chfsgui: return "例如：电脑 chfsgui 漫画"
        case .alist: return "例如：AList 网盘"
        case .nas: return "例如：家里 NAS"
        case .standard: return "例如：WebDAV 服务器"
        }
    }

    private func applyPreset(_ newPreset: WebDAVServerPreset) {
        let oldDefaultPort = String(preset.defaultPort)
        let oldDefaultPath = preset.defaultBasePath
        preset = newPreset
        scheme = newPreset.defaultScheme
        if !portFieldTouched || portText == oldDefaultPort {
            portText = String(newPreset.defaultPort)
            portFieldTouched = false
        }
        if basePath == oldDefaultPath || basePath.isEmpty {
            basePath = newPreset.defaultBasePath
        }
        shouldAppendSlashAtFolderPathEnd = newPreset.defaultAppendSlash
    }

    private func buildDraftConfig() -> WebDAVServerConfig {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName: String
        if !rawName.isEmpty {
            finalName = rawName
        } else if preset == .chfsgui {
            finalName = trimmedHost.isEmpty ? "chfsgui" : "chfsgui (\(trimmedHost))"
        } else {
            finalName = trimmedHost.isEmpty ? "WebDAV 服务器" : trimmedHost
        }

        let resolvedPort = Int(portText) ?? preset.defaultPort
        let resolvedPublicPort = Int(publicPortText) ?? (publicScheme == "https" ? 443 : 80)

        return WebDAVServerConfig(
            id: editingConfig?.id ?? UUID().uuidString,
            name: finalName,
            preset: preset,
            scheme: scheme,
            host: trimmedHost,
            port: resolvedPort,
            basePath: basePath,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            hasPublicAddress: hasPublicAddress,
            publicScheme: publicScheme,
            publicHost: publicHost.trimmingCharacters(in: .whitespacesAndNewlines),
            publicPort: resolvedPublicPort,
            publicBasePath: publicBasePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? basePath : publicBasePath,
            supportRangeRequest: supportRangeRequest,
            shouldAppendSlashAtFolderPathEnd: shouldAppendSlashAtFolderPathEnd,
            ignoreCertificateErrors: ignoreCertificateErrors,
            showInDiscover: showInDiscover,
            createdAt: editingConfig?.createdAt ?? Date()
        )
    }

    private func testAndSave(saveAfterTest: Bool) async {
        errorMessage = nil
        testDiagnostic = nil
        let draft = buildDraftConfig()
        guard !draft.host.isEmpty else {
            errorMessage = "请输入主机地址（例如电脑局域网 IP 192.168.1.x）"
            return
        }

        isTesting = true
        defer { isTesting = false }

        do {
            let diag = try await WebDAVClient.shared.testConnection(config: draft)
            testDiagnostic = diag
            if diag.supportsRange == false && draft.supportRangeRequest {
                // 保持用户设置或提示，仅当明确保存时继续写入
            }
            if saveAfterTest {
                WebDAVServerStore.shared.upsert(draft)
                onSaved?(draft)
                dismiss()
            }
        } catch let err as WebDAVClientError {
            if case let .certificateUntrusted(failedHost, _) = err {
                certPromptHost = failedHost
                showingCertAlert = true
                errorMessage = err.localizedDescription
            } else {
                errorMessage = err.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
