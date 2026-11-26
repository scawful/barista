import Foundation

/// Shared preferences domain across `barista-agent` and `Barista Files.app`
/// (`dev.barista.shared`), so sidebar sizing, custom icons, folder views,
/// gallery settings, and Hub dismissals stay in sync across both binaries.
enum BaristaDefaults {
  static let suiteName = "dev.barista.shared"
  private static let migratedKey = "BaristaDefaultsMigratedV1"
  private static let knownKeys = [
    "BaristaFilesSidebarFontSize",
    "BaristaFilesSidebarCustomIcons",
    "BaristaFilesFolderViews",
    "BaristaFilesDefaultView",
    "BaristaFilesLayout",
    "BaristaFilesIconShape",
    "BaristaFilesIconsFollowWidth",
    "BaristaFilesShowSidebar",
    "BaristaFilesShowPreview",
    "BaristaFilesShowTabBar",
    "BaristaFilesSidebarWidth",
    "BaristaFilesPreviewWidth",
    "BaristaFilesCollapsedSections",
    "BaristaFilesColumns",
    "BaristaFilesGalleryStrip",
    "BaristaHubDismissed",
    "BaristaDockBrowserCompactList",
    "BaristaGroupCollapsed",
    "Gallery.layout",
    "Gallery.size",
    "Gallery.share",
  ]

  static let shared: UserDefaults = {
    let suite = UserDefaults(suiteName: suiteName) ?? .standard
    migrateIfNeeded(from: .standard, to: suite)
    return suite
  }()

  static func migrateIfNeeded(from source: UserDefaults = .standard, to destination: UserDefaults) {
    guard destination !== source, !destination.bool(forKey: migratedKey) else { return }
    for key in knownKeys where destination.object(forKey: key) == nil {
      if let value = source.object(forKey: key) {
        destination.set(value, forKey: key)
      }
    }
    destination.set(true, forKey: migratedKey)
  }
}
