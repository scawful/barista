import AppKit
import BaristaControlPanelCore
import SwiftUI

struct ContentView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.undoManager) private var undoManager
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Group {
      switch model.surface {
      case .style: StyleSurface()
      case .layout: LayoutSurface()
      case .keys: KeysSurface()
      case .system: SystemSurface()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(WindowPolicyApplier())
    .overlay(alignment: .bottom) { ToastView() }
    .toolbar {
      ToolbarItem(placement: .navigation) {
        StatusLine()
      }
      ToolbarItem(placement: .principal) {
        Picker("Surface", selection: $model.surface) {
          ForEach(Surface.allCases) { surface in
            Text(surface.title).tag(surface)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }
      ToolbarItem(placement: .primaryAction) {
        Button {
          model.reloadBar()
        } label: {
          Label("Reload Bar", systemImage: "arrow.clockwise")
        }
        .help("sketchybar --reload (⌘R)")
      }
    }
    .tint(model.tint(for: colorScheme))
    .onAppear { model.attach(undoManager: undoManager) }
    .onChange(of: undoManager) { _, manager in model.attach(undoManager: manager) }
  }
}

/// Bar running · yabai layout · last reload, in the toolbar.
struct StatusLine: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { context in
      HStack(spacing: 6) {
        StatusDot(on: model.status.sampled ? model.status.process("sketchybar") != nil : nil)
        Text(text(now: context.date))
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(.horizontal, 6)
      .help("SketchyBar process, the current Space's yabai layout, and the last reload")
    }
  }

  private func text(now: Date) -> String {
    guard model.status.sampled else { return "Checking…" }
    var parts: [String] = []
    if let bar = model.status.process("sketchybar") {
      if let reload = model.lastReload {
        let age = now.timeIntervalSince(reload)
        parts.append("Bar reloaded " + (age < 60 ? "just now" : "\(AppModel.duration(age)) ago"))
      } else {
        parts.append("Bar up \(AppModel.duration(bar.elapsed))")
      }
    } else {
      parts.append("Bar not running")
    }
    if let layout = model.status.layout { parts.append(layout) }
    if let applied = model.lastApplied, now.timeIntervalSince(applied) < 120 { parts.append("saved") }
    return parts.joined(separator: " · ")
  }
}

struct ToastView: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    if let toast = model.toast {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: toast.symbol)
          .foregroundStyle(color(toast.kind))
          .font(.title3)
        VStack(alignment: .leading, spacing: 2) {
          Text(toast.message).font(.callout.weight(.medium))
          if let detail = toast.detail {
            Text(detail)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(3)
              .textSelection(.enabled)
          }
        }
        Spacer(minLength: 0)
        Button {
          model.dismissToast()
        } label: {
          Image(systemName: "xmark").font(.caption.weight(.semibold))
        }
        .buttonStyle(.borderless)
      }
      .padding(12)
      .frame(maxWidth: 460)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
      .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
      .padding(.bottom, 18)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .id(toast.id)
    }
  }

  private func color(_ kind: Toast.Kind) -> Color {
    switch kind {
    case .success: return .green
    case .info: return .accentColor
    case .error: return .orange
    }
  }
}

/// Applies `PanelWindow` (normal level, this Space only, standard window)
/// when the content joins its window.
struct WindowPolicyApplier: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { Probe() }
  func updateNSView(_ view: NSView, context: Context) {}

  final class Probe: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      MainActor.assumeIsolated { PanelWindow.apply(to: window) }
    }
  }
}
