import SwiftUI

/// WebDAV 远程服务器列表与管理中心（支持点击服务器直达目录浏览、编辑、删除与一键添加 chfsgui）
public struct WebDAVServersView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appVisualTheme) private var visualTheme
    @ObservedObject private var serverStore = WebDAVServerStore.shared

    public let embeddedInNavigation: Bool

    @State private var showingAddSheet = false
    @State private var addDefaultPreset: WebDAVServerPreset = .chfsgui
    @State private var editingServer: WebDAVServerConfig?
    @State private var pendingDeleteServer: WebDAVServerConfig?

    public init(embeddedInNavigation: Bool = false) {
        self.embeddedInNavigation = embeddedInNavigation
    }

    private var themePalette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    public var body: some View {
        if embeddedInNavigation {
            contentList
        } else {
            CompatNavigationContainer {
                contentList
            }
        }
    }

    private var contentList: some View {
        List {
            if serverStore.servers.isEmpty {
                emptySection
            } else {
                Section {
                    ForEach(serverStore.servers) { server in
                        NavigationLink {
                            WebDAVBrowserView(server: server)
                        } label: {
                            serverRow(server)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeleteServer = server
                            } label: {
                                Label("删除", systemImage: "trash")
                            }

                            Button {
                                editingServer = server
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                        .contextMenu {
                            Button {
                                editingServer = server
                            } label: {
                                Label("编辑配置", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                pendingDeleteServer = server
                            } label: {
                                Label("删除服务器", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text("已连接服务器（点击进入浏览目录）")
                } footer: {
                    Text("点击任意服务器可自由浏览电脑文件夹；遇到散图目录或 .cbz/.zip/.epub 压缩包即可直接流式阅读或加入书架。")
                }
                .themeListRowSurface(visualTheme)
            }

            chfsguiGuideSection
        }
        .compatTopScrollEdgeSoftEffect()
        .compatScrollContentBackgroundHidden()
        .background(ArchivePageBackground())
        .navigationTitle("WebDAV 服务器")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if !embeddedInNavigation {
                    Button("完成") {
                        dismiss()
                    }
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    addDefaultPreset = .chfsgui
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加 WebDAV 服务器")
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            WebDAVConfigSheet(defaultPreset: addDefaultPreset)
                .environmentObject(store)
        }
        .sheet(item: $editingServer) { target in
            WebDAVConfigSheet(editingConfig: target)
                .environmentObject(store)
        }
        .alert(
            "删除「\(pendingDeleteServer?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteServer != nil },
                set: { if !$0 { pendingDeleteServer = nil } }
            )
        ) {
            Button("取消", role: .cancel) { pendingDeleteServer = nil }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteServer {
                    serverStore.delete(serverID: target.id)
                }
                pendingDeleteServer = nil
            }
        } message: {
            Text("删除后将移除该 WebDAV 服务器配置并从发现页隐藏。")
        }
    }

    private var emptySection: some View {
        Section {
            VStack(spacing: 14) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 40))
                    .foregroundStyle(themePalette.accent)

                Text("暂未配置 WebDAV 服务器")
                    .font(.headline)
                    .foregroundStyle(themePalette.ink)

                Text("支持连接 Windows 电脑端 chfsgui、AList / OpenList 或 NAS，直接流式阅读电脑里的散图文件夹与数 GB 大体积 ZIP / CBZ 压缩包。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    addDefaultPreset = .chfsgui
                    showingAddSheet = true
                } label: {
                    Label("一键配置 chfsgui (端口 90)", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .foregroundStyle(themePalette.onAccent)
                        .background(
                            RoundedRectangle(cornerRadius: themePalette.isArchive ? 6 : 10, style: .continuous)
                                .fill(themePalette.accent)
                        )
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        }
        .themeListRowSurface(visualTheme)
    }

    private var chfsguiGuideSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("chfsgui 连接小贴士", systemImage: "desktopcomputer")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(themePalette.ink)

                Text("1. 在电脑打开 chfsgui 后查看界面上方显示的局域网 IP 与端口（常见端口为 90）。\n2. 路径保持 /webdav，若未配置用户密码规则直接留空即可。\n3. 遇到散图文件夹或 3GB+ 大压缩包无需等待下载，点开即通过 HTTP Range 206 按页秒开阅读。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(.vertical, 4)
        }
        .themeListRowSurface(visualTheme)
    }

    @ViewBuilder
    private func serverRow(_ server: WebDAVServerConfig) -> some View {
        let isPublicActive = serverStore.activePublicServerIDs.contains(server.id)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(themePalette.accentSoft)
                    .frame(width: 40, height: 40)
                Text(server.preset.shortBadge)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(themePalette.accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(server.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(themePalette.ink)
                        .lineLimit(1)

                    if server.supportRangeRequest {
                        Text("Range 流式")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .foregroundStyle(.green)
                    }

                    if isPublicActive {
                        Text("公网")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .foregroundStyle(.blue)
                    }
                }

                Text(server.displayAddressSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                editingServer = server
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑 \(server.name)")
        }
        .padding(.vertical, 2)
    }
}
