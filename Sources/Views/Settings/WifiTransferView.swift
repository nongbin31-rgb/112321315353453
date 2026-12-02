import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// App 内「WiFi 局域网传书」控制面板（二维码扫码、地址一键复制、实时分片进度、降亮度护屏、访问密码保护）
public struct WifiTransferView: View {
    public var embeddedInNavigation: Bool = false

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var manager = WifiTransferManager.shared

    @AppStorage("keda_online_wifi_keep_running_on_close_v1") private var keepRunningAfterClose: Bool = true

    @State private var copiedToast = false
    @State private var showingCredentialSheet = false
    @State private var draftUsername = ""
    @State private var draftPassword = ""
    @State private var manuallyStoppedInSession = false

    public init(embeddedInNavigation: Bool = false) {
        self.embeddedInNavigation = embeddedInNavigation
    }

    public var body: some View {
        Group {
            if embeddedInNavigation {
                mainList
            } else {
                CompatNavigationContainer {
                    mainList
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") {
                                    dismiss()
                                }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showingCredentialSheet) {
            credentialEditorSheet
        }
        .onAppear {
            manager.bind(store: store)
            manager.refreshNetworkAddress()
            if !manager.isRunning && !manager.isStarting && !manuallyStoppedInSession {
                manager.start(store: store)
            }
        }
        .onDisappear {
            manager.restoreScreenBrightnessTemporarily()
            if !keepRunningAfterClose && manager.activeTransfers.isEmpty {
                manager.stop()
            }
        }
    }

    private var mainList: some View {
        List {
            Section {
                serverHeroCard
                    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
            } footer: {
                Text("确保电脑/平板与当前设备处于同一 Wi-Fi（或连接此设备的个人热点），在浏览器打开上方地址即可拖拽上传 CBZ / ZIP / PDF / EPUB、多卷合集文件夹或散装图片文件夹。")
            }
            .themeListRowSurface(store.appVisualTheme)

            if !manager.activeTransfers.isEmpty {
                Section("正在接收文件") {
                    ForEach(manager.activeTransfers) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "arrow.down.doc.fill")
                                    .foregroundColor(.accentColor)
                                Text(item.fileName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Int((item.progress * 100).rounded()))%")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundColor(.accentColor)
                            }
                            ProgressView(value: item.progress)
                            Text("\(OfflineDownloadManager.formatBytes(item.receivedBytes)) / \(OfflineDownloadManager.formatBytes(item.totalBytes))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section {
                Toggle("传书期间保持屏幕常亮", isOn: $manager.keepScreenAwake)

                HStack {
                    Toggle("传书时自动降低屏幕亮度", isOn: $manager.dimScreenWhileRunning)
                    if manager.isRunning && manager.dimScreenWhileRunning {
                        Button("点亮") {
                            manager.restoreScreenBrightnessTemporarily()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                    }
                }

                Toggle("关闭面板后保持后台局域网监听", isOn: $keepRunningAfterClose)
                Toggle("App 启动时自动开启 WiFi 传书", isOn: $manager.autoStartOnLaunch)
            } header: {
                Text("电源与护屏策略")
            } footer: {
                Text("大体积漫画传输期间建议开启「保持屏幕常亮」以防系统锁屏中断局域网连接；开启「降低屏幕亮度」可在长传时省电护屏，退出页面将自动恢复原亮度。")
            }

            Section {
                Toggle("启用浏览器访问密码认证", isOn: $manager.authEnabled)

                if manager.authEnabled {
                    HStack {
                        Label("当前凭证", systemImage: "key.fill")
                        Spacer()
                        Text("\(manager.authUsername) / \(String(repeating: "•", count: max(4, min(manager.authPassword.count, 8))))")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("修改") {
                            draftUsername = manager.authUsername
                            draftPassword = manager.authPassword
                            showingCredentialSheet = true
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.plain)
                    }
                }
            } header: {
                Text("安全认证")
            } footer: {
                Text("在公共局域网环境下建议开启密码认证，防止同一网络下的无关设备浏览或改动你的本地漫画库。")
            }

            if !manager.recentLogs.isEmpty {
                Section("本次传书记录") {
                    ForEach(manager.recentLogs) { log in
                        HStack(spacing: 10) {
                            Image(systemName: log.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(log.isError ? Color.orange : Color.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(log.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(log.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                }
                .themeListRowSurface(store.appVisualTheme)
            }
        }
        .compatTopScrollEdgeSoftEffect()
        .compatScrollContentBackgroundHidden()
        .background(ArchivePageBackground())
        .environment(\.appVisualTheme, store.appVisualTheme)
        .navigationTitle("WiFi 局域网传书")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var serverHeroCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Circle()
                    .fill(manager.isRunning ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 9, height: 9)
                Text(manager.isRunning ? "局域网服务运行中" : (manager.isStarting ? "正在启动服务..." : "服务已停止"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(manager.isRunning ? Color.green : Color.secondary)
                Spacer()
                Button {
                    if manager.isRunning {
                        manuallyStoppedInSession = true
                        manager.stop()
                    } else {
                        manuallyStoppedInSession = false
                        manager.start(store: store)
                    }
                } label: {
                    Text(manager.isRunning ? "停止服务" : "开启服务")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            (manager.isRunning ? Color.red.opacity(0.13) : Color.accentColor.opacity(0.15)),
                            in: Capsule()
                        )
                        .foregroundStyle(manager.isRunning ? Color.red : Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if let urlStr = manager.serverURLString {
                if let qrImage = WifiTransferManager.generateQRCode(from: urlStr) {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 152, height: 152)
                        .padding(12)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                }

                VStack(spacing: 6) {
                    Text("在电脑或平板浏览器输入以下地址")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(urlStr)
                        .font(.system(size: 19, weight: .bold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }

                Button {
                    #if canImport(UIKit)
                    UIPasteboard.general.string = urlStr
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                    withAnimation(.easeInOut(duration: 0.2)) {
                        copiedToast = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            copiedToast = false
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedToast ? "checkmark" : "doc.on.doc")
                        Text(copiedToast ? "已复制访问地址" : "复制局域网地址")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text(manager.errorMessage ?? "服务当前处于关闭状态，点击右上角「开启服务」即可启动局域网传书。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button {
                        manuallyStoppedInSession = false
                        manager.refreshNetworkAddress()
                        manager.start(store: store)
                    } label: {
                        Label("重新检测网络并启动", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 12)
            }
        }
    }

    private var credentialEditorSheet: some View {
        CompatNavigationContainer {
            Form {
                Section("设置浏览器访问账号与密码") {
                    TextField("用户名", text: $draftUsername)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("密码", text: $draftPassword)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            }
            .navigationTitle("修改访问凭证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showingCredentialSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        manager.updateCredentials(username: draftUsername, password: draftPassword)
                        showingCredentialSheet = false
                    }
                    .disabled(
                        draftUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        draftPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }
}
