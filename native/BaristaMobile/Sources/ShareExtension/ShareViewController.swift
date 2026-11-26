import BaristaCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@objc(ShareViewController)
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let root = ShareComposerView(
      extensionContext: extensionContext,
      onFinish: { [weak self] in
        self?.extensionContext?.completeRequest(returningItems: nil)
      },
      onCancel: { [weak self] in
        self?.extensionContext?.cancelRequest(withError: NSError(domain: "BaristaMobileShare", code: 0))
      }
    )
    let host = UIHostingController(rootView: root)
    addChild(host)
    host.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(host.view)
    NSLayoutConstraint.activate([
      host.view.topAnchor.constraint(equalTo: view.topAnchor),
      host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    host.didMove(toParent: self)
  }
}

private enum ShareDestinationMode: String, CaseIterable, Identifiable {
  case uploadAndShow = "Upload & Show"
  case uploadOnly = "Upload File"
  case dispatchAgent = "Send to Agent"

  var id: String { rawValue }
}

private struct SharedPayloadItem: Identifiable {
  let id = UUID()
  let fileName: String
  let data: Data
}

private struct ShareComposerView: View {
  let extensionContext: NSExtensionContext?
  let onFinish: () -> Void
  let onCancel: () -> Void

  @State private var mode: ShareDestinationMode = .uploadAndShow
  @State private var roots: [FSRoot] = []
  @State private var targetDir = ""
  @State private var provider = "auto"
  @State private var note = ""
  @State private var payloadItems: [SharedPayloadItem] = []
  @State private var textPreview = ""
  @State private var busy = false
  @State private var errorMessage: String?

  private let client = BaristaClient()

  var body: some View {
    NavigationStack {
      Form {
        if !BaristaSharedStore.loadConfig().isConfigured {
          Text("Open Barista first to pair with your Mac before sharing.")
            .foregroundStyle(.orange)
        } else {
          Section("Action") {
            Picker("Mode", selection: $mode) {
              ForEach(ShareDestinationMode.allCases) { item in
                Text(item.rawValue).tag(item)
              }
            }
            .pickerStyle(.segmented)
          }

          Section("Destination") {
            if !roots.isEmpty {
              Picker("Mac Folder", selection: $targetDir) {
                ForEach(roots) { root in
                  Text(root.name).tag(root.path)
                }
              }
            } else {
              TextField("Mac Folder Path", text: $targetDir)
                .textInputAutocapitalization(.never)
            }
            if mode == .dispatchAgent {
              Picker("Provider", selection: $provider) {
                Text("Auto").tag("auto")
                Text("agy").tag("agy")
                Text("Gemini").tag("agy-sdk")
                Text("Claude").tag("claude")
                Text("Codex").tag("codex")
                Text("Local AI").tag("local")
              }
            }
          }

          Section(mode == .dispatchAgent ? "Prompt / Instructions" : "Note for Shown to You") {
            TextEditor(text: $note)
              .frame(minHeight: 80)
          }

          Section("Items (\(payloadItems.count))") {
            if payloadItems.isEmpty {
              Text(textPreview.isEmpty ? "Reading shared item…" : textPreview)
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              ForEach(payloadItems) { item in
                Label(item.fileName, systemImage: "doc")
                  .font(.caption)
              }
            }
          }

          if let errorMessage {
            Section {
              Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
          }
        }
      }
      .navigationTitle("Send to Barista")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(busy ? "Sending…" : "Send") {
            Task { await submit() }
          }
          .disabled(busy || !BaristaSharedStore.loadConfig().isConfigured || payloadItems.isEmpty)
        }
      }
      .task {
        await loadExtensionItems()
        if BaristaSharedStore.loadConfig().isConfigured {
          if let loaded = try? await client.fsRoots() {
            roots = loaded
            if targetDir.isEmpty {
              targetDir = loaded.first(where: { $0.name == "Downloads" })?.path ?? loaded.first?.path ?? ""
            }
          }
        }
      }
    }
  }

  private func loadExtensionItems() async {
    let inputItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
    var collected: [SharedPayloadItem] = []

    for extItem in inputItems {
      for provider in extItem.attachments ?? [] {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) {
          if let url = loaded as? URL, let data = try? Data(contentsOf: url) {
            collected.append(SharedPayloadItem(fileName: url.lastPathComponent, data: data))
          } else if let img = loaded as? UIImage, let data = img.jpegData(compressionQuality: 0.92) {
            collected.append(SharedPayloadItem(fileName: "shared-\(Int(Date().timeIntervalSince1970)).jpg", data: data))
          } else if let data = loaded as? Data {
            collected.append(SharedPayloadItem(fileName: "shared-\(Int(Date().timeIntervalSince1970)).png", data: data))
          }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                  let url = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL,
                  let data = try? Data(contentsOf: url) {
          collected.append(SharedPayloadItem(fileName: url.lastPathComponent, data: data))
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                  let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                  let data = (url.absoluteString + "\n").data(using: .utf8) {
          textPreview = url.absoluteString
          collected.append(SharedPayloadItem(fileName: "link-\(Int(Date().timeIntervalSince1970)).txt", data: data))
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                  let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String,
                  let data = text.data(using: .utf8) {
          textPreview = text
          collected.append(SharedPayloadItem(fileName: "note-\(Int(Date().timeIntervalSince1970)).md", data: data))
        }
      }
    }
    payloadItems = collected
  }

  private func submit() async {
    guard !targetDir.isEmpty else {
      errorMessage = "Choose a destination folder."
      return
    }
    busy = true
    errorMessage = nil
    defer { busy = false }
    do {
      var uploadedPaths: [String] = []
      for item in payloadItems {
        let up = try await client.upload(data: item.data, fileName: item.fileName, toDir: targetDir)
        uploadedPaths.append(up.path)
        if mode == .uploadAndShow {
          try await client.showOnMac(path: up.path, note: note, from: "iOS Share")
        }
      }
      if mode == .dispatchAgent {
        let promptText = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPrompt = promptText.isEmpty ? "Inspect the attached shared file(s)." : promptText
        _ = try await client.dispatch(provider: provider, prompt: finalPrompt, cwd: targetDir, files: uploadedPaths)
      }
      onFinish()
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
