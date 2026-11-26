import BaristaCore
import SwiftUI

@main
struct BaristaMobileApp: App {
  @StateObject private var store = BaristaAppState()
  @StateObject private var theme = BaristaThemeSettings.shared
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      RootTabView()
        .environmentObject(store)
        .environmentObject(theme)
        .tint(theme.accentColor)
        .preferredColorScheme(theme.preferredColorScheme)
        .onOpenURL { url in
          store.handleDeepLink(url)
        }
        .onChange(of: scenePhase) { _, phase in
          if phase == .active {
            store.reloadConfig()
            Task { await store.reconnect(force: false) }
          }
        }
        .sheet(item: Binding(
          get: { store.previewURL.map(IdentifiableURL.init(url:)) },
          set: { item in
            if item == nil, let old = store.previewURL {
              try? FileManager.default.removeItem(at: old.deletingLastPathComponent())
              store.previewURL = nil
            }
          }
        )) { wrapped in
          QuickLookSheet(url: wrapped.url)
            .tint(theme.accentColor)
            .preferredColorScheme(theme.preferredColorScheme)
        }
        .sheet(item: $store.dispatchPreset) { draft in
          DispatchSheet(draft: draft)
            .environmentObject(store)
            .environmentObject(theme)
            .tint(theme.accentColor)
            .preferredColorScheme(theme.preferredColorScheme)
        }
        .sheet(item: $store.activeFileViewer) { req in
          RemoteFileViewerSheet(request: req)
            .environmentObject(store)
            .environmentObject(theme)
            .tint(theme.accentColor)
            .preferredColorScheme(theme.preferredColorScheme)
        }
    }
  }
}

struct RootTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @EnvironmentObject private var theme: BaristaThemeSettings

  var body: some View {
    TabView(selection: $store.selectedTab) {
      HubTabView()
        .tabItem { Label("Hub", systemImage: "square.grid.2x2") }
        .badge(store.needsCount)
        .tag(BaristaTab.hub)

      ChatTabView()
        .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }
        .badge(store.unackedChatCount)
        .tag(BaristaTab.chat)

      AgentsTabView()
        .tabItem { Label("Agents", systemImage: "cpu") }
        .tag(BaristaTab.agents)

      FilesTabView()
        .tabItem { Label("Files", systemImage: "folder") }
        .tag(BaristaTab.files)
    }
    .onChange(of: store.selectedTab) { _, tab in
      if tab == .settings {
        store.selectedTab = .hub
        store.showSettings = true
      }
    }
    .sheet(isPresented: $store.showSettings) {
      SettingsTabView()
        .environmentObject(store)
        .environmentObject(theme)
        .tint(theme.accentColor)
        .preferredColorScheme(theme.preferredColorScheme)
    }
    .sheet(isPresented: $store.showLocalModels) {
      LocalModelsView()
        .environmentObject(store)
        .environmentObject(theme)
        .tint(theme.accentColor)
        .preferredColorScheme(theme.preferredColorScheme)
    }
    .sheet(isPresented: $store.showTokenomics) {
      NavigationStack {
        TokenomicsView()
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Done") { store.showTokenomics = false }
            }
          }
      }
      .environmentObject(store)
      .environmentObject(theme)
      .tint(theme.accentColor)
      .preferredColorScheme(theme.preferredColorScheme)
    }
    .sheet(isPresented: $store.showQRScanner) {
      QRScannerSheet { code in
        store.showQRScanner = false
        if let parsed = BaristaPairing.parse(uri: code) {
          let updated = BaristaSharedStore.applyPairing(parsed)
          store.config = updated
          store.showSettings = false
          store.statusMessage = ("Paired with \(updated.host)", false)
          Task { await store.reconnect(force: true) }
        } else {
          store.statusMessage = ("Scanned QR wasn't a Barista pair link.", true)
        }
      }
    }
    .task(id: store.connectionIdentity) {
      if store.config.isConfigured {
        await store.reconnect(force: false)
        await store.listenForEvents()
      } else {
        store.connectionState = .idle
      }
    }
  }
}
