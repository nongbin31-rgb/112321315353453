import SwiftUI

@main
public struct KedaOnlineReaderApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = AppStore()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(store)
                .environment(\.appVisualTheme, store.appVisualTheme)
                .environment(\.appGlassBlur, store.appGlassBlur)
                .environment(\.appGlassOpacity, store.appGlassOpacity)
                .tint(store.appVisualTheme.isArchive ? AppTheme.palette(for: .archive).ink : .accentColor)
                .onAppear {
                    store.applyWindowInterfaceStyle()
                    WifiTransferManager.shared.bindAndAutoStartIfNeeded(store: store)
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        store.applyWindowInterfaceStyle()
                        WifiTransferManager.shared.bind(store: store)
                        WifiTransferManager.shared.refreshNetworkAddress()
                    } else if newPhase == .background {
                        store.flushPersistenceSynchronously()
                    }
                }
        }
    }
}
