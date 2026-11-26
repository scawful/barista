import BaristaCore
import SwiftUI
import UIKit

struct NewChatSheet: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme

  var initialProvider: String = "local"
  var initialCwd: String = ""
  var onCreated: (ChatThreadEntry) -> Void

  @State private var provider: String
  @State private var model = ""
  @State private var title = ""
  @State private var cwd: String
  @State private var systemPrompt = ""
  @State private var initialMessage = ""
  @State private var creating = false
  @State private var showModelsSheet = false
  @State private var showSystemPrompt = false

  private let providerChoices: [(id: String, subtitle: String)] = [
    ("local", "LM Studio / Ollama"),
    ("agy", "Workspace agent"),
    ("gemini", "Fast Gemini lane"),
    ("claude", "Claude Code"),
    ("codex", "OpenAI Codex"),
    ("cursor", "Cursor Agent"),
  ]

  init(initialProvider: String = "local", initialCwd: String = "", onCreated: @escaping (ChatThreadEntry) -> Void) {
    self.initialProvider = initialProvider
    self.initialCwd = initialCwd
    self.onCreated = onCreated
    _provider = State(initialValue: initialProvider.isEmpty ? "local" : initialProvider)
    _cwd = State(initialValue: initialCwd)
  }

  private var chatCapableLocalModels: [LocalModelEntry] {
    (store.localModels?.models ?? []).filter { $0.kind != "embedding" }
  }

  var body: some View {
    NavigationStack {
      Form {
        if case .offline(let msg) = store.connectionState {
          Section {
            BaristaDisconnectedBanner(
              message: msg,
              isConnecting: false,
              onReconnect: { Task { await store.reconnect(force: true) } },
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

        Section("Choose Agent or Local AI") {
          LazyVGrid(
            columns: [
              GridItem(.flexible(), spacing: 10),
              GridItem(.flexible(), spacing: 10),
            ],
            spacing: 10
          ) {
            ForEach(providerChoices, id: \.id) { choice in
              let active = provider == choice.id
              let tint = AgentIdentity.chatProviderColor(for: choice.id)
              Button {
                provider = choice.id
                store.triggerHaptic(.light)
              } label: {
                HStack(spacing: BaristaTheme.Spacing.sm) {
                  AgentAvatar(agent: choice.id, size: 36)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(AgentIdentity.chatProviderName(for: choice.id))
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    Text(choice.subtitle)
                      .font(.caption2)
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                  Spacer(minLength: 0)
                }
                .padding(.horizontal, BaristaTheme.Spacing.md)
                .padding(.vertical, BaristaTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  active
                    ? tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme))
                    : Color(.tertiarySystemGroupedBackground)
                )
                .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.card))
                .overlay(
                  RoundedRectangle(cornerRadius: BaristaTheme.Radius.card)
                    .stroke(
                      active
                        ? tint.opacity(colorScheme == .dark ? 0.85 : 0.75)
                        : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)),
                      lineWidth: active ? 1.5 : BaristaTheme.hairlineWidth
                    )
                )
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.vertical, 4)
        }

        if provider == "local" {
          Section("Local Model") {
            if !chatCapableLocalModels.isEmpty {
              Picker("Model", selection: $model) {
                Text("Auto (Loaded / First)").tag("")
                ForEach(chatCapableLocalModels) { m in
                  Text("\(m.loaded ? "● " : "")\(m.displayName)\(m.params.isEmpty ? "" : " (\(m.params))")")
                    .tag(m.identifier)
                }
              }
            } else {
              Text("No local models detected yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Button {
              showModelsSheet = true
            } label: {
              Label("Load / Unload Local Models", systemImage: "memorychip")
            }

            DisclosureGroup("System Prompt (Optional)", isExpanded: $showSystemPrompt) {
              TextEditor(text: $systemPrompt)
                .frame(minHeight: 70)
                .font(.subheadline)
            }
          }
        } else {
          Section("Workspace & Model") {
            if let projects = store.snapshot?.projects, !projects.isEmpty {
              Picker("Project Folder", selection: $cwd) {
                Text("Default Workspace").tag("")
                ForEach(projects) { proj in
                  Text(proj.name).tag(proj.path)
                }
              }
            }
            TextField("Optional cwd path", text: $cwd)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .font(.caption.monospaced())

            TextField("Optional model override", text: $model)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
          }
        }

        Section("Thread Details (Optional)") {
          TextField("Chat title (auto from first message)", text: $title)
          TextField("First message to send right away…", text: $initialMessage, axis: .vertical)
            .lineLimit(2...5)
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .navigationTitle("New Chat")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            Task { await create() }
          } label: {
            if creating {
              ProgressView()
            } else {
              Text("Start")
            }
          }
          .disabled(creating)
        }
      }
      .sheet(isPresented: $showModelsSheet) {
        LocalModelsView { chosen in
          provider = "local"
          model = chosen.identifier
        }
        .environmentObject(store)
      }
      .task {
        if store.localModels == nil {
          await store.refreshLocalModels()
        }
        if model.isEmpty && provider == "local", let firstLoaded = chatCapableLocalModels.first(where: \.loaded) {
          model = firstLoaded.identifier
        }
      }
    }
  }

  private func create() async {
    creating = true
    defer { creating = false }
    if let created = await store.createChatThread(
      provider: provider,
      model: model,
      title: title,
      cwd: cwd,
      systemPrompt: systemPrompt,
      initialMessage: initialMessage
    ) {
      dismiss()
      onCreated(created)
    }
  }
}

struct DirectChatRoomView: View {
  @EnvironmentObject private var store: BaristaAppState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  let threadID: String
  var onDeleted: (() -> Void)? = nil

  @State private var fallbackThread: ChatThreadEntry?
  @State private var draftText = ""
  @State private var replyToTurn: ChatTurnEntry?
  @State private var attachedFile = ""
  @State private var sending = false
  @State private var showModelsSheet = false
  @State private var selectedModelOverride = ""
  @State private var distanceFromBottom = false
  @FocusState private var composerFocused: Bool

  private var thread: ChatThreadEntry? {
    store.chatThreads.first(where: { $0.id == threadID }) ?? fallbackThread
  }

  private var messages: [ChatTurnEntry] {
    thread?.messages ?? []
  }

  private var turnsByID: [String: ChatTurnEntry] {
    Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
  }

  private var isThinking: Bool {
    thread?.status == "thinking"
  }

  private var threadTitle: String {
    guard let thread else { return "Direct Chat" }
    let trimmed = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? AgentIdentity.chatProviderName(for: thread.provider) : trimmed
  }

  private var threadSubtitle: String {
    guard let thread else { return "Loading…" }
    let providerName = AgentIdentity.chatProviderName(for: thread.provider)
    let activeModel = !selectedModelOverride.isEmpty ? selectedModelOverride : thread.model
    let shortModel = ChatUIFormat.shortModelName(activeModel, maxLength: 18)
    let modelSuffix = shortModel.isEmpty ? "" : " · \(shortModel)"
    return "\(providerName)\(modelSuffix) ▾"
  }

  var body: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .bottomTrailing) {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 6) {
              if messages.isEmpty {
                emptyChatState
              } else {
                ForEach(Array(messages.enumerated()), id: \.element.id) { idx, turn in
                  if shouldShowDayHeader(at: idx) {
                    Text(BaristaFormat.dayBucket(turn.timestamp))
                      .font(.caption2.weight(.semibold))
                      .foregroundStyle(.secondary)
                      .padding(.horizontal, 10)
                      .padding(.vertical, 3)
                      .background(Color(.tertiarySystemFill))
                      .clipShape(Capsule())
                      .padding(.vertical, 6)
                  }

                  let grouped = isGroupedWithPrevious(at: idx)
                  DirectChatBubbleRow(
                    turn: turn,
                    provider: thread?.provider ?? "local",
                    groupedWithPrevious: grouped,
                    quotedTurn: turn.replyTo.isEmpty ? nil : turnsByID[turn.replyTo],
                    onReply: {
                      replyToTurn = turn
                      composerFocused = true
                      store.triggerHaptic(.light)
                    },
                    onShareToAFS: {
                      shareReplyToAFS(turn.text, thread: thread)
                    },
                    onCancel: {
                      Task { await store.cancelChatTurn(threadID: threadID) }
                    }
                  )
                  .id(turn.id)
                }
              }

              Color.clear
                .frame(height: 8)
                .id("direct-bottom")
                .onAppear { distanceFromBottom = false }
                .onDisappear { distanceFromBottom = true }
            }
            .padding(.horizontal, BaristaTheme.Spacing.md)
            .padding(.vertical, BaristaTheme.Spacing.sm)
            .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
            .frame(maxWidth: .infinity)
          }
          .scrollDismissesKeyboard(.interactively)
          .onTapGesture {
            dismissKeyboard()
          }
          .refreshable {
            await store.refreshChatThread(id: threadID)
          }
          .onAppear { scrollToBottom(proxy: proxy, animated: false) }
          .onChange(of: messages.count) { _, _ in scrollToBottom(proxy: proxy, animated: true) }
          .onChange(of: messages.last?.text) { _, _ in scrollToBottom(proxy: proxy, animated: false) }

          if distanceFromBottom && !messages.isEmpty {
            ChatScrollToBottomButton {
              scrollToBottom(proxy: proxy, animated: true)
            }
            .padding(.trailing, 14)
            .padding(.bottom, BaristaTheme.Spacing.md)
          }
        }
      }

      composerDock
    }
    .background(Color(.systemGroupedBackground))
    .navigationTitle(threadTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(.visible, for: .navigationBar)
    .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
    .toolbar {
      ToolbarItem(placement: .principal) {
        Menu {
          if let thread {
            if thread.provider == "local" {
              Button {
                showModelsSheet = true
              } label: {
                Label("Load / Switch Local Model", systemImage: "memorychip")
              }
            }
            if !thread.cwd.isEmpty {
              Button {
                UIPasteboard.general.string = thread.cwd
                store.triggerHaptic(.light)
              } label: {
                Label("Workspace: \(BaristaTheme.prettyPath(thread.cwd))", systemImage: "folder")
              }
            }
            if !thread.externalSessionID.isEmpty {
              Button {
                UIPasteboard.general.string = thread.externalSessionID
                store.triggerHaptic(.light)
              } label: {
                Label("Resumable Session", systemImage: "arrow.triangle.2.circlepath")
              }
            }
            Divider()
            if let last = messages.last(where: { $0.role == "assistant" && !$0.text.isEmpty }) {
              Button {
                shareReplyToAFS(last.text, thread: thread)
              } label: {
                Label("Share Last Reply to AFS", systemImage: "square.and.arrow.up")
              }
            }
          }
          Button {
            Task { await store.refreshChatThread(id: threadID) }
          } label: {
            Label("Reload", systemImage: "arrow.clockwise")
          }
          Divider()
          Button(role: .destructive) {
            Task {
              await store.deleteChatThread(id: threadID)
              onDeleted?()
              dismiss()
            }
          } label: {
            Label("Delete Chat", systemImage: "trash")
          }
        } label: {
          VStack(spacing: 1) {
            Text(threadTitle)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text(threadSubtitle)
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .accessibilityLabel("\(threadTitle), \(threadSubtitle)")
      }

      if isThinking {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await store.cancelChatTurn(threadID: threadID) }
          } label: {
            Image(systemName: "stop.circle.fill")
              .foregroundStyle(.red)
          }
          .accessibilityLabel("Stop Generation")
        }
      }
    }
    .sheet(isPresented: $showModelsSheet) {
      LocalModelsView { chosen in
        selectedModelOverride = chosen.identifier
      }
      .environmentObject(store)
    }
    .task {
      if let resp = try? await store.client.chatThread(id: threadID), let t = resp.thread {
        fallbackThread = t
      }
    }
    .task(id: isThinking) {
      guard isThinking else { return }
      while !Task.isCancelled && isThinking {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if !Task.isCancelled && isThinking {
          await store.refreshChatThread(id: threadID)
        }
      }
    }
  }

  private var emptyChatState: some View {
    VStack(spacing: 14) {
      if let thread {
        AgentAvatar(agent: thread.provider, size: 54)
        Text(threadTitle)
          .font(.title3.bold())
        Text("Start chatting directly with \(AgentIdentity.chatProviderName(for: thread.provider)). Swipe down anytime to dismiss the keyboard.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 24)

        VStack(spacing: 8) {
          ForEach(["What's our current status?", "Summarize what we worked on last", "Help me brainstorm the next step"], id: \.self) { starter in
            Button {
              draftText = starter
              Task { await send() }
            } label: {
              Text(starter)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(Capsule())
                .overlay(
                  Capsule()
                    .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
                )
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    .frame(maxWidth: sizeClass == .regular ? 520 : .infinity)
    .padding(.top, 44)
  }

  private var composerDock: some View {
    VStack(spacing: 6) {
      if replyToTurn != nil || !attachedFile.isEmpty || !selectedModelOverride.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            if let reply = replyToTurn {
              ChatDismissChip(
                icon: "arrowshape.turn.up.left.fill",
                text: "Reply: \(String(reply.text.prefix(24)))",
                tint: .blue
              ) {
                replyToTurn = nil
              }
            }
            if !attachedFile.isEmpty {
              ChatDismissChip(
                icon: "paperclip",
                text: URL(fileURLWithPath: attachedFile).lastPathComponent,
                tint: .purple
              ) {
                attachedFile = ""
              }
            }
            if !selectedModelOverride.isEmpty {
              ChatDismissChip(
                icon: "cpu",
                text: ChatUIFormat.shortModelName(selectedModelOverride, maxLength: 20),
                tint: .pink
              ) {
                selectedModelOverride = ""
              }
            }
          }
          .padding(.horizontal, BaristaTheme.Spacing.md)
        }
      }

      HStack(alignment: .bottom, spacing: BaristaTheme.Spacing.sm) {
        Menu {
          if thread?.provider == "local" {
            Button {
              showModelsSheet = true
            } label: {
              Label("Load / Switch Local Model", systemImage: "memorychip")
            }
          }
          if let shown = store.snapshot?.shown, !shown.isEmpty {
            Menu("Attach Recent File") {
              ForEach(shown.prefix(6)) { item in
                Button(item.name) { attachedFile = item.path }
              }
            }
          }
          Section("Quick Prompts") {
            ForEach(["Summarize this cleanly", "Check for edge cases", "Give me 3 next options"], id: \.self) { chip in
              Button(chip) { draftText = draftText.isEmpty ? chip : "\(draftText) \(chip)" }
            }
          }
        } label: {
          Image(systemName: "plus.circle.fill")
            .font(.system(size: 26))
            .foregroundStyle(.secondary)
        }
        .padding(.bottom, 3)

        TextField("Message \(AgentIdentity.chatProviderName(for: thread?.provider ?? "agent"))…", text: $draftText, axis: .vertical)
          .lineLimit(1...5)
          .padding(.vertical, 6)
          .focused($composerFocused)

        if isThinking {
          Button {
            Task { await store.cancelChatTurn(threadID: threadID) }
          } label: {
            Image(systemName: "stop.circle.fill")
              .font(.system(size: 30))
              .foregroundStyle(.red)
          }
          .padding(.bottom, 1)
        } else {
          Button {
            Task { await send() }
          } label: {
            Image(systemName: "arrow.up.circle.fill")
              .font(.system(size: 30))
              .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
          }
          .disabled(!canSend)
          .padding(.bottom, 1)
        }
      }
      .padding(.horizontal, BaristaTheme.Spacing.sm)
      .padding(.vertical, 5)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer))
      .overlay(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.composer)
          .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
      )
      .padding(.horizontal, BaristaTheme.Spacing.md)
      .padding(.vertical, BaristaTheme.Spacing.sm)
    }
    .frame(maxWidth: sizeClass == .regular ? 760 : .infinity)
    .frame(maxWidth: .infinity)
    .background(Color(.systemGroupedBackground))
  }

  private var canSend: Bool {
    !sending && (!draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachedFile.isEmpty)
  }

  private func shouldShowDayHeader(at idx: Int) -> Bool {
    guard idx > 0 else { return true }
    return BaristaFormat.dayBucket(messages[idx].timestamp) != BaristaFormat.dayBucket(messages[idx - 1].timestamp)
  }

  private func isGroupedWithPrevious(at idx: Int) -> Bool {
    guard idx > 0 else { return false }
    let prev = messages[idx - 1]
    let cur = messages[idx]
    return prev.role == cur.role && BaristaFormat.dayBucket(prev.timestamp) == BaristaFormat.dayBucket(cur.timestamp)
  }

  private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
    DispatchQueue.main.async {
      if animated {
        withAnimation(.easeOut(duration: 0.2)) {
          proxy.scrollTo("direct-bottom", anchor: .bottom)
        }
      } else {
        proxy.scrollTo("direct-bottom", anchor: .bottom)
      }
    }
  }

  private func dismissKeyboard() {
    composerFocused = false
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  private func shareReplyToAFS(_ text: String, thread: ChatThreadEntry?) {
    let snippet = "[\(AgentIdentity.chatProviderName(for: thread?.provider ?? "agent"))]: \(text)"
    Task {
      _ = await store.sendAFSMessage(
        to: "all",
        text: snippet,
        msgType: "status",
        topic: "barista",
        project: thread?.cwd ?? "",
        ring: false
      )
      store.triggerNotificationHaptic(.success)
    }
  }

  private func send() async {
    let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !attachedFile.isEmpty else { return }
    sending = true
    store.triggerHaptic(.light)
    let replyID = replyToTurn?.id ?? ""
    let file = attachedFile
    let model = selectedModelOverride
    draftText = ""
    replyToTurn = nil
    attachedFile = ""
    let ok = await store.sendChatMessage(threadID: threadID, text: text, model: model, replyTo: replyID, attachedFile: file)
    if !ok {
      draftText = text
    }
    sending = false
  }
}

private struct DirectChatBubbleRow: View {
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.colorScheme) private var colorScheme

  let turn: ChatTurnEntry
  let provider: String
  let groupedWithPrevious: Bool
  let quotedTurn: ChatTurnEntry?
  let onReply: () -> Void
  let onShareToAFS: () -> Void
  let onCancel: () -> Void

  private var isUser: Bool { turn.role == "user" }
  private var isThinking: Bool { turn.status == "thinking" || turn.status == "streaming" }

  var body: some View {
    HStack(alignment: .bottom, spacing: BaristaTheme.Spacing.sm) {
      if isUser {
        Spacer(minLength: 48)
        userBubble
          .frame(maxWidth: sizeClass == .regular ? 520 : .infinity, alignment: .trailing)
      } else {
        if groupedWithPrevious {
          Color.clear.frame(width: 28, height: 1)
        } else {
          AgentAvatar(agent: provider, status: isThinking ? "working" : nil, size: 28)
        }
        assistantBubble
          .frame(maxWidth: sizeClass == .regular ? 520 : .infinity, alignment: .leading)
        Spacer(minLength: sizeClass == .regular ? 48 : 28)
      }
    }
    .padding(.top, groupedWithPrevious ? 1 : 6)
    .swipeToReply(onReply: onReply)
    .contextMenu {
      Button(action: onReply) {
        Label("Reply", systemImage: "arrowshape.turn.up.left")
      }
      if !turn.text.isEmpty {
        Button {
          UIPasteboard.general.string = turn.text
        } label: {
          Label("Copy", systemImage: "doc.on.doc")
        }
        if !isUser {
          Button(action: onShareToAFS) {
            Label("Share to AFS Group Chat", systemImage: "bubble.left.and.bubble.right")
          }
        }
      }
    }
  }

  private var userBubble: some View {
    VStack(alignment: .trailing, spacing: 4) {
      if let quotedTurn {
        quoteBar(quotedTurn, onBlue: true)
      }
      CompactMarkdownView(text: turn.text, isOnDarkAccent: true, baseFontSize: 15)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Color.accentColor)
        .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))

      HStack(spacing: 5) {
        if !turn.deliveryNote.isEmpty {
          Text(turn.deliveryNote)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Text(BaristaFormat.shortTimestamp(turn.timestamp))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
  }

  private var assistantBubble: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !groupedWithPrevious {
        HStack(spacing: 6) {
          Text(AgentIdentity.chatProviderName(for: provider))
            .font(.caption.bold())
            .foregroundStyle(AgentIdentity.chatProviderColor(for: provider))
          if !turn.model.isEmpty {
            Text(ChatUIFormat.shortModelName(turn.model, maxLength: 22))
              .font(.caption2.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        if isThinking && turn.text.isEmpty {
          HStack(spacing: 8) {
            PulsingTypingDots()
            if !turn.deliveryNote.isEmpty {
              Text(turn.deliveryNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop", action: onCancel)
              .font(.caption2.bold())
              .foregroundStyle(.red)
          }
        } else {
          if let quotedTurn, quotedTurn.role != "user" {
            quoteBar(quotedTurn, onBlue: false)
          }
          CompactMarkdownView(text: turn.text, isOnDarkAccent: false, baseFontSize: 15)
          if turn.status == "error" {
            Label("Failed / Stopped", systemImage: "exclamationmark.triangle.fill")
              .font(.caption2)
              .foregroundStyle(.orange)
          }
        }

        HStack(spacing: 8) {
          if let tokOut = turn.tokensOut, let ms = turn.durationMs {
            Text("\(tokOut) tok · \(String(format: "%.1fs", Double(ms) / 1000.0))")
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          } else if isThinking && !turn.text.isEmpty {
            Text("Streaming…")
              .font(.caption2)
              .foregroundStyle(.teal)
          }
          Spacer()
          Text(BaristaFormat.shortTimestamp(turn.timestamp))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, BaristaTheme.Spacing.md)
      .padding(.vertical, 9)
      .background(Color(.secondarySystemGroupedBackground))
      .clipShape(RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble))
      .overlay(
        RoundedRectangle(cornerRadius: BaristaTheme.Radius.bubble)
          .stroke(
            turn.status == "error"
              ? Color.orange.opacity(colorScheme == .dark ? 0.55 : 0.45)
              : Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)),
            lineWidth: BaristaTheme.hairlineWidth
          )
      )
    }
  }

  private func quoteBar(_ parent: ChatTurnEntry, onBlue: Bool) -> some View {
    ChatQuoteBar(
      senderName: parent.role == "user" ? "You" : AgentIdentity.chatProviderName(for: provider),
      text: parent.text,
      tint: AgentIdentity.chatProviderColor(for: provider),
      onDarkAccent: onBlue
    )
  }
}

private struct PulsingTypingDots: View {
  @State private var phase = 0

  var body: some View {
    HStack(spacing: 4) {
      ForEach(0..<3, id: \.self) { idx in
        Circle()
          .fill(Color.secondary)
          .frame(width: 7, height: 7)
          .opacity(phase == idx ? 1.0 : 0.35)
          .scaleEffect(phase == idx ? 1.15 : 0.9)
      }
    }
    .task {
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 280_000_000)
        phase = (phase + 1) % 3
      }
    }
  }
}

// MARK: - Shared Chat UI Helpers

struct ChatQuoteBar: View {
  let senderName: String
  let text: String
  let tint: Color
  let onDarkAccent: Bool

  var body: some View {
    HStack(spacing: 6) {
      RoundedRectangle(cornerRadius: 1.5)
        .fill(onDarkAccent ? Color.white.opacity(0.65) : tint)
        .frame(width: 2.5)
      VStack(alignment: .leading, spacing: 1) {
        Text(senderName)
          .font(.caption2.bold())
        Text(text)
          .font(.caption2)
          .lineLimit(2)
      }
      .foregroundStyle(onDarkAccent ? Color.white.opacity(0.9) : Color.secondary)
    }
    .padding(.vertical, 3)
  }
}

struct ChatDismissChip: View {
  @Environment(\.colorScheme) private var colorScheme
  let icon: String
  let text: String
  let tint: Color
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: BaristaTheme.Spacing.xs) {
      Image(systemName: icon)
        .font(.caption2)
      Text(text)
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
      Button(action: onDismiss) {
        Image(systemName: "xmark.circle.fill")
          .font(.caption2)
      }
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 4)
    .background(tint.opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
    .foregroundStyle(tint)
    .clipShape(Capsule())
    .overlay(
      Capsule()
        .stroke(tint.opacity(BaristaTheme.hairlineOpacity(for: colorScheme) * 0.75), lineWidth: 0.5)
    )
  }
}

struct ChatScrollToBottomButton: View {
  @Environment(\.colorScheme) private var colorScheme
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.down")
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.primary)
        .frame(width: 34, height: 34)
        .background(.regularMaterial, in: Circle())
        .overlay(
          Circle()
            .stroke(Color(.separator).opacity(BaristaTheme.hairlineOpacity(for: colorScheme)), lineWidth: BaristaTheme.hairlineWidth)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 4, y: 2)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Scroll to bottom")
  }
}

private struct SwipeToReplyModifier: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme
  let onReply: () -> Void

  @State private var dragX: CGFloat = 0
  @State private var swipeTriggered = false

  func body(content: Content) -> some View {
    ZStack(alignment: .leading) {
      if dragX > 4 {
        Image(systemName: "arrowshape.turn.up.left.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(swipeTriggered ? Color.accentColor : Color.secondary)
          .frame(width: 28, height: 28)
          .background(
            Circle()
              .fill((swipeTriggered ? Color.accentColor : Color.secondary).opacity(BaristaTheme.tonalOpacity(for: colorScheme)))
          )
          .scaleEffect(swipeTriggered ? 1.05 : min(1.0, 0.6 + dragX / 80.0))
          .opacity(Double(min(1.0, dragX / 28.0)))
          .padding(.leading, 4)
      }

      content
        .offset(x: dragX)
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 20, coordinateSpace: .local)
        .onChanged { value in
          guard value.translation.width > 0,
                abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
          dragX = min(56, value.translation.width * 0.6)
          if dragX >= 36 && !swipeTriggered {
            swipeTriggered = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
          }
        }
        .onEnded { _ in
          if swipeTriggered {
            onReply()
          }
          withAnimation(.spring(duration: 0.2)) {
            dragX = 0
          }
          swipeTriggered = false
        }
    )
  }
}

extension View {
  func swipeToReply(onReply: @escaping () -> Void) -> some View {
    modifier(SwipeToReplyModifier(onReply: onReply))
  }
}
