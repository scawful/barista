import BaristaCore
import SwiftUI
import UIKit

struct LocalModelsView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var sizeClass

  var onStartChat: ((LocalModelEntry) -> Void)?

  @State private var busyModelKey: String?
  @State private var unloadingAll = false
  @State private var selectedContext = 8192
  @State private var showEmbeddings = false

  private var inventory: LocalModelsResponse {
    store.localModels ?? LocalModelsResponse()
  }

  private var loadedModels: [LocalModelEntry] {
    inventory.models.filter { $0.loaded && $0.kind != "embedding" }
  }

  private var unloadedModels: [LocalModelEntry] {
    inventory.models.filter { !$0.loaded && $0.kind != "embedding" }
  }

  private var embeddingModels: [LocalModelEntry] {
    inventory.models.filter { $0.kind == "embedding" }
  }

  private var serverTitle: String {
    if inventory.lmStudioReachable { return "LM Studio Online" }
    if inventory.ollamaReachable { return "Ollama Online" }
    return "Local Server Offline"
  }

  private var serverSubtitle: String {
    var parts = [inventory.lmsAvailable ? "lms CLI ready" : "lms CLI missing"]
    if inventory.ollamaReachable {
      parts.append("Ollama ready")
    }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    NavigationStack {
      Group {
        if !store.config.isConfigured {
          BaristaUnpairedView(
            onScanQR: {
              dismiss()
              store.showQRScanner = true
            },
            onSettings: {
              dismiss()
              store.showSettings = true
            }
          )
          .background(Color(.systemGroupedBackground))
        } else {
          modelsList
            .frame(maxWidth: sizeClass == .regular ? 720 : .infinity)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
        }
      }
      .navigationTitle("Local AI Models")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        if store.config.isConfigured {
          ToolbarItem(placement: .topBarTrailing) {
            Menu {
              Picker("Load Context", selection: $selectedContext) {
                Text("4K context").tag(4096)
                Text("8K context").tag(8192)
                Text("16K context").tag(16384)
                Text("32K context").tag(32768)
              }
              Divider()
              Button {
                Task { await store.refreshLocalModels() }
              } label: {
                Label("Refresh Models", systemImage: "arrow.clockwise")
              }
            } label: {
              BaristaToolbarPill(text: "Ctx: \(selectedContext / 1024)K ▾", tint: .secondary)
            }
            .accessibilityLabel("Load context \(selectedContext / 1024)K")
          }
        }
      }
    }
  }

  private var modelsList: some View {
    List {
      if case .offline(let msg) = store.connectionState {
        Section {
          BaristaDisconnectedBanner(
            message: msg,
            isConnecting: false,
            onReconnect: {
              Task {
                await store.reconnect(force: true)
                await store.refreshLocalModels()
              }
            },
            onScanQR: {
              dismiss()
              store.showQRScanner = true
            },
            onSettings: {
              dismiss()
              store.showSettings = true
            }
          )
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
        }
      }

      Section {
        HStack(spacing: BaristaTheme.Spacing.md) {
          let isOnline = inventory.lmStudioReachable || inventory.ollamaReachable
          AgentAvatar(agent: "local", status: isOnline ? "working" : "idle", size: 38)
          VStack(alignment: .leading, spacing: 2) {
            Text(serverTitle)
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
            Text(serverSubtitle)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: BaristaTheme.Spacing.sm)
          if !loadedModels.isEmpty {
            Button(role: .destructive) {
              Task { await unloadAll() }
            } label: {
              if unloadingAll {
                ProgressView()
                  .controlSize(.small)
              } else {
                Text("Unload All")
                  .font(.caption.weight(.semibold))
                  .padding(.horizontal, 10)
                  .padding(.vertical, 5)
                  .foregroundStyle(Color.red)
                  .background(Capsule().fill(Color.red.opacity(BaristaTheme.tonalOpacity(for: colorScheme))))
                  .overlay(
                    Capsule()
                      .stroke(Color.red.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
                  )
              }
            }
            .buttonStyle(.plain)
            .disabled(unloadingAll || busyModelKey != nil)
          }
        }
        .padding(.vertical, 2)
      }

      Section("Loaded in Memory (\(loadedModels.count))") {
        if loadedModels.isEmpty {
          Text("No chat models loaded in RAM/VRAM right now.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(loadedModels) { model in
            modelRow(model, isLoaded: true)
          }
        }
      }

      Section("Downloaded on Mac (\(unloadedModels.count))") {
        if unloadedModels.isEmpty {
          Text("No unloaded LLM/VLM models reported by LM Studio or Ollama.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          ForEach(unloadedModels) { model in
            modelRow(model, isLoaded: false)
          }
        }
      }

      if !embeddingModels.isEmpty {
        Section {
          DisclosureGroup("Embedding Models (\(embeddingModels.count))", isExpanded: $showEmbeddings) {
            ForEach(embeddingModels) { model in
              modelRow(model, isLoaded: model.loaded)
            }
          }
        }
      }
    }
    .listStyle(.insetGrouped)
    .refreshable {
      await store.refreshLocalModels()
    }
    .task {
      await store.refreshLocalModels()
    }
  }

  private func modelRow(_ model: LocalModelEntry, isLoaded: Bool) -> some View {
    let busy = busyModelKey == "\(model.backend):\(model.id)"
    let canChat = model.kind != "embedding"
    let actionTint: Color = isLoaded ? .red : .accentColor

    return HStack(spacing: BaristaTheme.Spacing.md) {
      if canChat {
        Button {
          startChat(with: model)
        } label: {
          modelSummary(model, isLoaded: isLoaded)
        }
        .buttonStyle(.plain)
      } else {
        modelSummary(model, isLoaded: isLoaded)
      }

      Button {
        Task {
          if isLoaded {
            await unload(model)
          } else {
            await load(model)
          }
        }
      } label: {
        if busy {
          ProgressView()
            .controlSize(.small)
            .frame(minWidth: 56, minHeight: 26)
        } else {
          Text(isLoaded ? "Unload" : "Load")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .foregroundStyle(actionTint)
            .background(
              Capsule()
                .fill(actionTint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
            )
            .overlay(
              Capsule()
                .stroke(actionTint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: 0.5)
            )
        }
      }
      .buttonStyle(.plain)
      .disabled(busy || unloadingAll)
    }
    .padding(.vertical, 2)
    .listRowBackground(Color(.secondarySystemGroupedBackground))
    .contextMenu {
      if canChat {
        Button {
          startChat(with: model)
        } label: {
          Label("Start Direct Chat", systemImage: "bubble.left.fill")
        }
      }
      Button {
        Task {
          if isLoaded {
            await unload(model)
          } else {
            await load(model)
          }
        }
      } label: {
        Label(isLoaded ? "Unload Model" : "Load Model", systemImage: isLoaded ? "eject" : "arrow.down.circle")
      }
      Button {
        UIPasteboard.general.string = model.identifier
        store.triggerHaptic(.light)
      } label: {
        Label("Copy Model ID", systemImage: "doc.on.doc")
      }
    }
  }

  private func modelSummary(_ model: LocalModelEntry, isLoaded: Bool) -> some View {
    HStack(spacing: BaristaTheme.Spacing.md) {
      BaristaStatusDot(
        color: isLoaded ? .green : Color.secondary.opacity(colorScheme == .dark ? 0.45 : 0.35),
        size: 8
      )

      VStack(alignment: .leading, spacing: 2) {
        Text(model.displayName)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(2)

        Text(metadataLine(for: model, isLoaded: isLoaded))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer(minLength: BaristaTheme.Spacing.xs)
    }
    .contentShape(Rectangle())
  }

  private func metadataLine(for model: LocalModelEntry, isLoaded: Bool) -> String {
    var parts: [String] = [model.backend == "ollama" ? "Ollama" : "LM Studio"]
    if !model.params.isEmpty {
      parts.append(model.params)
    }
    if !model.quantization.isEmpty {
      parts.append(model.quantization)
    }
    let ctx = isLoaded && model.loadedContextLength > 0 ? model.loadedContextLength : model.maxContextLength
    let ctxText = ChatUIFormat.shortContextLength(ctx)
    if !ctxText.isEmpty {
      parts.append(ctxText)
    } else if model.sizeBytes > 0 {
      parts.append(BaristaFormat.byteCount(model.sizeBytes))
    }
    return parts.joined(separator: " · ")
  }

  private func startChat(with model: LocalModelEntry) {
    guard model.kind != "embedding" else { return }
    if let onStartChat {
      dismiss()
      onStartChat(model)
    } else {
      Task {
        if let created = await store.createChatThread(
          provider: "local",
          model: model.identifier,
          title: model.displayName
        ) {
          dismiss()
          store.activeDirectChatID = created.id
          store.selectedTab = .chat
        }
      }
    }
  }

  private func load(_ model: LocalModelEntry) async {
    let key = "\(model.backend):\(model.id)"
    busyModelKey = key
    defer { busyModelKey = nil }
    let ctx = model.maxContextLength > 0 ? min(selectedContext, model.maxContextLength) : selectedContext
    _ = await store.loadLocalModel(model: model.id, backend: model.backend, contextLength: ctx)
  }

  private func unload(_ model: LocalModelEntry) async {
    let key = "\(model.backend):\(model.id)"
    busyModelKey = key
    defer { busyModelKey = nil }
    _ = await store.unloadLocalModel(identifier: model.identifier, all: false, backend: model.backend)
  }

  private func unloadAll() async {
    unloadingAll = true
    defer { unloadingAll = false }
    _ = await store.unloadLocalModel(all: true, backend: "lmstudio")
    if inventory.ollamaReachable {
      _ = await store.unloadLocalModel(all: true, backend: "ollama")
    }
  }
}
