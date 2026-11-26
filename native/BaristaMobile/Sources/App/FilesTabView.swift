import BaristaCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FilesTabView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @State private var searchText = ""
  @State private var searchResults: [FSEntry] = []
  @State private var searching = false
  @State private var selectedFolder: SelectedFolder?
  @State private var columnVisibility: NavigationSplitViewVisibility = .all

  private struct SelectedFolder: Hashable {
    let path: String
    let title: String
  }

  var body: some View {
    if !store.config.isConfigured {
      NavigationStack {
        BaristaUnpairedView(
          onScanQR: { store.showQRScanner = true },
          onSettings: { store.showSettings = true }
        )
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Mac Files")
      }
    } else if sizeClass == .regular {
      NavigationSplitView(columnVisibility: $columnVisibility) {
        filesList(isSplit: true)
          .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
      } detail: {
        if let selectedFolder {
          FolderBrowserView(initialPath: selectedFolder.path, title: selectedFolder.title)
            .id(selectedFolder.path)
        } else {
          ContentUnavailableView(
            "Select a Folder",
            systemImage: "folder",
            description: Text("Choose a Mac folder or search result from the sidebar to browse files.")
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(.systemGroupedBackground))
          .navigationTitle("Mac Files")
          .navigationBarTitleDisplayMode(.inline)
        }
      }
    } else {
      NavigationStack {
        filesList(isSplit: false)
      }
    }
  }

  @ViewBuilder
  private func filesList(isSplit: Bool) -> some View {
    Group {
      if isSplit {
        List(selection: $selectedFolder) {
          filesListContent(isSplit: true)
        }
      } else {
        List {
          filesListContent(isSplit: false)
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle("Mac Files")
    .searchable(text: $searchText, prompt: "Search ~/src, .context, Downloads…")
    .onSubmit(of: .search) {
      Task { await runSearch() }
    }
    .onChange(of: searchText) { _, newVal in
      if newVal.trimmingCharacters(in: .whitespaces).isEmpty {
        searchResults = []
      }
    }
    .refreshable {
      await loadRoots()
    }
    .task(id: store.connectionIdentity) {
      if store.config.isConfigured && store.roots.isEmpty {
        await loadRoots()
      }
    }
  }

  @ViewBuilder
  private func filesListContent(isSplit: Bool) -> some View {
    if case .offline(let msg) = store.connectionState {
      Section {
        BaristaDisconnectedBanner(
          message: msg,
          isConnecting: false,
          onReconnect: { Task { await store.reconnect(force: true) } },
          onScanQR: { store.showQRScanner = true },
          onSettings: { store.showSettings = true }
        )
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
        .selectionDisabled()
      }
    }

    if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
      Section("Search Results") {
        if searching {
          ProgressView("Searching…")
            .selectionDisabled()
        } else if searchResults.isEmpty {
          Text("No matching files")
            .foregroundStyle(.secondary)
            .selectionDisabled()
        } else {
          ForEach(searchResults) { entry in
            if entry.isDir {
              if isSplit {
                FSEntryRow(entry: entry, siblings: [], store: store, showParentPath: true, showDisclosure: false) {
                  Task { await loadRoots() }
                }
                .tag(SelectedFolder(path: entry.path, title: entry.name))
              } else {
                NavigationLink {
                  FolderBrowserView(initialPath: entry.path, title: entry.name)
                } label: {
                  FSEntryRow(entry: entry, siblings: [], store: store, showParentPath: true, showDisclosure: false) {
                    Task { await loadRoots() }
                  }
                }
              }
            } else {
              FSEntryRow(entry: entry, siblings: [], store: store, showParentPath: true) {
                Task { await loadRoots() }
              }
              .selectionDisabled()
            }
          }
        }
      }
    } else {
      if !store.roots.isEmpty {
        Section("Mac Folders") {
          ForEach(store.roots) { root in
            if isSplit {
              rootRowContent(root)
                .contentShape(Rectangle())
                .tag(SelectedFolder(path: root.path, title: root.name))
            } else {
              NavigationLink {
                FolderBrowserView(initialPath: root.path, title: root.name)
              } label: {
                rootRowContent(root)
              }
            }
          }
        }
      } else if case .offline = store.connectionState {
        Section("Mac Folders") {
          Text("Cached folders will appear here once synced.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .selectionDisabled()
        }
      }

      if let shown = store.snapshot?.shown, !shown.isEmpty {
        Section("Recently Shown") {
          ForEach(shown.prefix(5)) { item in
            let kind = FileViewerKind.detect(path: item.path)
            let iconTint: Color = kind.accentColor == .secondary ? .secondary : kind.accentColor
            let parentDir = URL(fileURLWithPath: item.path).deletingLastPathComponent().path
            let prettyParent = BaristaTheme.prettyPath(parentDir)
            let trimmedNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            Button {
              store.openFile(path: item.path)
            } label: {
              HStack(spacing: BaristaTheme.Spacing.md) {
                RoundedRectangle(cornerRadius: 8)
                  .fill(iconTint == .secondary ? Color(.tertiarySystemFill) : iconTint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
                  .frame(width: 32, height: 32)
                  .overlay(
                    Image(systemName: kind.symbolName)
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(iconTint)
                  )
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  if !prettyParent.isEmpty {
                    Text(prettyParent)
                      .font(.caption.monospaced())
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                      .truncationMode(.middle)
                  }
                  if !trimmedNote.isEmpty {
                    Text(trimmedNote)
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                }
                Spacer()
                if !item.time.isEmpty {
                  let age = BaristaFormat.relativeAge(item.time)
                  if !age.isEmpty {
                    Text(age)
                      .font(.caption2.monospacedDigit())
                      .foregroundStyle(.tertiary)
                  }
                }
                Image(systemName: "chevron.right")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.tertiary)
              }
              .padding(.vertical, 2)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .selectionDisabled()
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
              Button(role: .destructive) {
                Task { await store.dismissShown(item) }
              } label: {
                Label("Dismiss", systemImage: "xmark")
              }
            }
          }
        }
      }
    }
  }

  private func rootRowContent(_ root: FSRoot) -> some View {
    let tint: Color = root.source == "dock" ? .orange : .accentColor
    return HStack(spacing: BaristaTheme.Spacing.md) {
      RoundedRectangle(cornerRadius: 8)
        .fill(tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
        .frame(width: 32, height: 32)
        .overlay(
          Image(systemName: root.icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
        )
      VStack(alignment: .leading, spacing: 2) {
        Text(root.name)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
        Text(BaristaTheme.prettyPath(root.path))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
    }
    .padding(.vertical, 2)
  }

  private func loadRoots() async {
    do {
      store.roots = try await store.client.fsRoots()
    } catch {
      store.statusMessage = (error.localizedDescription, true)
    }
  }

  private func runSearch() async {
    let query = searchText.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return }
    searching = true
    defer { searching = false }
    do {
      searchResults = try await store.client.fsSearch(query: query).entries
    } catch {
      store.statusMessage = (error.localizedDescription, true)
    }
  }
}

struct FolderBrowserView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme
  @State private var currentPath: String
  @State private var navTitle: String
  @State private var listing: FSListResponse?
  @State private var loading = false
  @State private var includeHidden = false
  @State private var sortBy = "name"
  @State private var kindFilter = "all"
  @State private var query = ""
  @State private var searchResults: [FSEntry]?
  @State private var showNewFolder = false
  @State private var newFolderName = ""
  @State private var showFileImporter = false
  @State private var showPhotoPicker = false
  @State private var selectedPhotos: [PhotosPickerItem] = []

  private static let kindOptions: [(id: String, title: String)] = [
    ("all", "All"),
    ("folders", "Folders"),
    ("images", "Images"),
    ("video", "Video"),
    ("code", "Code"),
    ("docs", "Docs"),
  ]

  init(initialPath: String, title: String) {
    _currentPath = State(initialValue: initialPath)
    _navTitle = State(initialValue: title)
  }

  private var displayedEntries: [FSEntry] {
    if let searchResults { return searchResults }
    return listing?.entries ?? []
  }

  private var imageSiblingPaths: [String] {
    displayedEntries
      .filter { !$0.isDir && FileViewerKind.detect(path: $0.path) == .image }
      .map(\.path)
  }

  var body: some View {
    List {
      if listing != nil || !currentPath.isEmpty {
        Section {
          VStack(alignment: .leading, spacing: BaristaTheme.Spacing.sm) {
            Text(BaristaTheme.prettyPath(currentPath))
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.head)

            if let crumbs = listing?.breadcrumbs, !crumbs.isEmpty {
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                  ForEach(Array(crumbs.enumerated()), id: \.element.id) { idx, crumb in
                    if idx > 0 {
                      Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                    let isCurrent = crumb.path == currentPath
                    let crumbLabel = BaristaTheme.prettyPath(crumb.path) == "~" ? "~" : crumb.name
                    Button {
                      navigate(to: crumb.path, title: crumb.name)
                    } label: {
                      Text(crumbLabel)
                        .font(.caption.weight(isCurrent ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                          isCurrent
                            ? Color.accentColor.opacity(BaristaTheme.tonalOpacity(for: colorScheme))
                            : Color(.secondarySystemGroupedBackground)
                        )
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                  }
                }
                .padding(.vertical, 1)
              }
            }

            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 7) {
                ForEach(Self.kindOptions, id: \.id) { opt in
                  let active = kindFilter == opt.id
                  Button {
                    kindFilter = opt.id
                    Task { await reload() }
                  } label: {
                    Text(opt.title)
                      .font(.caption.weight(.semibold))
                      .padding(.horizontal, 10)
                      .padding(.vertical, 5)
                      .background(active ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                      .foregroundStyle(active ? .white : .primary)
                      .clipShape(Capsule())
                      .overlay(
                        Capsule()
                          .stroke(
                            active ? Color.clear : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.8),
                            lineWidth: 0.5
                          )
                      )
                  }
                  .buttonStyle(.plain)
                }
              }
            }
          }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
      }

      if loading && displayedEntries.isEmpty {
        ProgressView("Loading folder…")
      } else if displayedEntries.isEmpty {
        ContentUnavailableView {
          Label("Empty Folder", systemImage: "folder")
        } description: {
          Text(kindFilter == "all" ? "Nothing in this folder." : "No \(kindFilter) files in this folder.")
        }
      } else {
        let showingSearch = searchResults != nil
        ForEach(displayedEntries) { entry in
          if entry.isDir {
            Button {
              navigate(to: entry.path, title: entry.name)
            } label: {
              FSEntryRow(entry: entry, siblings: [], store: store, showParentPath: showingSearch) {
                Task { await reload() }
              }
            }
            .buttonStyle(.plain)
          } else {
            let siblings = FileViewerKind.detect(path: entry.path) == .image ? imageSiblingPaths : []
            FSEntryRow(entry: entry, siblings: siblings, store: store, showParentPath: showingSearch) {
              Task { await reload() }
            }
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .scrollDismissesKeyboard(.interactively)
    .refreshable { await reload() }
    .frame(maxWidth: sizeClass == .regular ? 860 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.systemGroupedBackground).ignoresSafeArea())
    .navigationTitle(navTitle)
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, prompt: "Search in \(navTitle)…")
    .onSubmit(of: .search) { Task { await searchFolder() } }
    .onChange(of: query) { _, val in
      if val.trimmingCharacters(in: .whitespaces).isEmpty { searchResults = nil }
    }
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Menu {
          Button { showPhotoPicker = true } label: { Label("Upload Photo or Video", systemImage: "photo.on.rectangle") }
          Button { showFileImporter = true } label: { Label("Upload from Files", systemImage: "doc.badge.plus") }
          Divider()
          Button {
            newFolderName = ""
            showNewFolder = true
          } label: {
            Label("New Folder", systemImage: "folder.badge.plus")
          }
          Button {
            store.openDispatch(cwd: currentPath)
          } label: {
            Label("Open Agent in Folder", systemImage: "paperplane")
          }
        } label: {
          Image(systemName: "plus")
        }

        Menu {
          Picker("Sort By", selection: $sortBy) {
            Text("Name").tag("name")
            Text("Date Modified").tag("modified")
            Text("Size").tag("size")
          }
          Toggle("Show Hidden Files", isOn: $includeHidden)
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .onChange(of: sortBy) { _, _ in Task { await reload() } }
        .onChange(of: includeHidden) { _, _ in Task { await reload() } }
      }
    }
    .task(id: currentPath) { await reload() }
    .alert("New Folder", isPresented: $showNewFolder) {
      TextField("Folder name", text: $newFolderName)
      Button("Create") {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task {
          do {
            try await store.client.mkdir(parent: currentPath, name: name)
            await reload()
          } catch {
            store.statusMessage = (error.localizedDescription, true)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    }
    .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
      guard case .success(let urls) = result else { return }
      Task {
        for url in urls {
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          if let data = try? Data(contentsOf: url) {
            do {
              let up = try await store.client.upload(data: data, fileName: url.lastPathComponent, toDir: currentPath)
              store.statusMessage = ("Uploaded \(up.name)", false)
            } catch {
              store.statusMessage = (error.localizedDescription, true)
            }
          }
        }
        await reload()
      }
    }
    .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotos, matching: .any(of: [.images, .videos]))
    .onChange(of: selectedPhotos) { _, items in
      guard !items.isEmpty else { return }
      Task {
        for (idx, item) in items.enumerated() {
          if let data = try? await item.loadTransferable(type: Data.self) {
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = "ios-upload-\(Int(Date().timeIntervalSince1970))-\(idx).\(ext)"
            do {
              let up = try await store.client.upload(data: data, fileName: name, toDir: currentPath)
              store.statusMessage = ("Uploaded \(up.name)", false)
            } catch {
              store.statusMessage = (error.localizedDescription, true)
            }
          }
        }
        selectedPhotos = []
        await reload()
      }
    }
  }

  private func navigate(to path: String, title: String) {
    searchResults = nil
    query = ""
    currentPath = path
    navTitle = title
  }

  private func reload() async {
    loading = true
    defer { loading = false }
    do {
      listing = try await store.client.fsList(
        path: currentPath,
        includeHidden: includeHidden,
        sortBy: sortBy,
        kind: kindFilter
      )
    } catch {
      store.statusMessage = (error.localizedDescription, true)
    }
  }

  private func searchFolder() async {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return }
    loading = true
    defer { loading = false }
    do {
      searchResults = try await store.client.fsSearch(query: q, root: currentPath).entries
    } catch {
      store.statusMessage = (error.localizedDescription, true)
    }
  }
}

private struct FSEntryRow: View {
  @Environment(\.colorScheme) private var colorScheme
  let entry: FSEntry
  let siblings: [String]
  @ObservedObject var store: BaristaAppState
  var showParentPath: Bool = false
  var showDisclosure: Bool = true
  let onMutate: () -> Void

  @State private var showRename = false
  @State private var newName = ""
  @State private var confirmTrash = false

  private var viewerKind: FileViewerKind {
    FileViewerKind.detect(path: entry.path)
  }

  private var iconTint: Color {
    if entry.isDir { return .accentColor }
    return viewerKind.accentColor == .secondary ? .secondary : viewerKind.accentColor
  }

  private var iconName: String {
    entry.isDir ? "folder.fill" : viewerKind.symbolName
  }

  private var prettyParentPath: String {
    BaristaTheme.prettyPath(URL(fileURLWithPath: entry.path).deletingLastPathComponent().path)
  }

  var body: some View {
    Group {
      if entry.isDir {
        rowContent
      } else {
        Button {
          store.openFile(path: entry.path, siblings: siblings)
        } label: {
          rowContent
        }
        .buttonStyle(.plain)
      }
    }
    .contextMenu {
      if !entry.isDir {
        Button {
          store.openFile(path: entry.path, siblings: siblings)
        } label: { Label("Open Viewer", systemImage: "doc.richtext") }

        Button {
          Task { await store.downloadAndPreview(remotePath: entry.path) }
        } label: { Label("Quick Look", systemImage: "eye") }
      }

      Button {
        let dir = entry.isDir ? entry.path : URL(fileURLWithPath: entry.path).deletingLastPathComponent().path
        store.openChat(project: dir, attachedFile: entry.isDir ? "" : entry.path)
      } label: { Label("Discuss in Chat", systemImage: "bubble.left.and.bubble.right") }

      Button {
        Task {
          do {
            try await store.client.showOnMac(path: entry.path, note: "Sent from Barista iOS", from: "Barista iOS")
            store.statusMessage = ("Added \(entry.name) to Shown to You", false)
          } catch {
            store.statusMessage = (error.localizedDescription, true)
          }
        }
      } label: { Label("Show on Mac", systemImage: "macwindow") }

      Button {
        let dir = entry.isDir ? entry.path : URL(fileURLWithPath: entry.path).deletingLastPathComponent().path
        let files = entry.isDir ? [] : [entry.path]
        store.openDispatch(cwd: dir, files: files)
      } label: { Label("Send to Agent", systemImage: "paperplane") }

      Divider()

      Button {
        newName = entry.name
        showRename = true
      } label: { Label("Rename", systemImage: "pencil") }

      Button(role: .destructive) {
        confirmTrash = true
      } label: { Label("Move to Trash", systemImage: "trash") }
    }
    .alert("Rename \(entry.name)", isPresented: $showRename) {
      TextField("New name", text: $newName)
      Button("Rename") {
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != entry.name else { return }
        Task {
          do {
            try await store.client.rename(path: entry.path, newName: cleaned)
            onMutate()
          } catch {
            store.statusMessage = (error.localizedDescription, true)
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    }
    .confirmationDialog("Move \(entry.name) to Mac Trash?", isPresented: $confirmTrash, titleVisibility: .visible) {
      Button("Move to Trash", role: .destructive) {
        Task {
          do {
            try await store.client.trash(path: entry.path)
            onMutate()
          } catch {
            store.statusMessage = (error.localizedDescription, true)
          }
        }
      }
    }
  }

  private var rowContent: some View {
    HStack(spacing: BaristaTheme.Spacing.md) {
      RoundedRectangle(cornerRadius: 8)
        .fill(iconTint == .secondary ? Color(.tertiarySystemFill) : iconTint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
        .frame(width: 32, height: 32)
        .overlay(
          Image(systemName: iconName)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(iconTint)
        )

      VStack(alignment: .leading, spacing: 2) {
        Text(entry.name)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)

        if showParentPath && !prettyParentPath.isEmpty {
          Text(prettyParentPath)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }

        if !entry.isDir {
          HStack(spacing: 4) {
            Text(viewerKind.label)
              .font(.caption.weight(.medium))
              .foregroundStyle(viewerKind.accentColor)
            Text("· \(BaristaFormat.byteCount(entry.size))")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
            if !entry.modified.isEmpty {
              let age = BaristaFormat.relativeAge(entry.modified)
              if !age.isEmpty {
                Text("· \(age)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
            }
          }
          .lineLimit(1)
        }
      }

      Spacer()
      if entry.isDir && showDisclosure {
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }
}
