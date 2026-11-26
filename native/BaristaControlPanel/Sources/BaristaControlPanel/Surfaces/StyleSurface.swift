import BaristaControlPanelCore
import SwiftUI

/// Style: the live preview first, then themes, then the design tokens.
struct StyleSurface: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    Scrolling {
      StyleContent()
    }
    .inspector(isPresented: $model.inspectorShown) {
      ElementInspector()
        .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          model.inspectorShown.toggle()
        } label: {
          Label("Inspector", systemImage: "sidebar.trailing")
        }
        .help("Show or hide the inspector")
      }
    }
  }

}

/// The Style surface's scrolling content: preview, themes, tokens.
struct StyleContent: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      stage
      ThemeStrip()
      TokenGrid()
    }
    .padding(20)
  }

  private var stage: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Text("Preview").font(.headline)
        Text("Click anything to edit it").font(.callout).foregroundStyle(.secondary)
        Spacer()
        if let undo = model.undoTitle {
          Button {
            model.undoLast()
          } label: {
            Label(undo, systemImage: "arrow.uturn.backward")
          }
          .help("⌘Z")
        }
      }
      BarPreview(selection: Binding(get: { model.inspected }, set: { model.inspect($0) }))
    }
  }
}

/// One card per themes/*.lua; the current theme is outlined.
private struct ThemeStrip: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Themes").font(.headline)
        Text("Sets appearance.theme and the color tokens").font(.callout).foregroundStyle(.secondary)
      }
      Scrolling(axis: .horizontal) {
        HStack(spacing: 12) {
          ForEach(model.themes) { theme in
            ThemeCard(theme: theme, current: theme.name == model.themeName)
              .onTapGesture { model.applyTheme(theme) }
          }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
      }
    }
  }
}

private struct ThemeCard: View {
  let theme: Theme
  let current: Bool
  @State private var hovering = false

  var body: some View {
    let bar = theme.barBackground ?? RGBA(hex: "0xFF21162F")!
    let accent = StyleToken.accentNames.lazy.compactMap { theme.color($0) }.first ?? theme.color("WHITE") ?? bar
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(LinearGradient(colors: [bar.opaque.color.opacity(0.55), accent.opaque.color.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
        HStack(spacing: 4) {
          Circle().fill(accent.opaque.color).frame(width: 6, height: 6)
          Capsule().fill((theme.color("WHITE") ?? .clear).color.opacity(0.8)).frame(width: 26, height: 4)
          Spacer()
          ForEach(Array(theme.widgets.values.prefix(3).enumerated()), id: \.offset) { _, color in
            Capsule().fill(color.color).frame(width: 14, height: 8)
          }
        }
        .padding(.horizontal, 6)
        .frame(height: 16)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bar.color))
        .padding(5)
      }
      .frame(height: 64)
      HStack(spacing: 3) {
        ForEach(Array(theme.swatches.prefix(7).enumerated()), id: \.offset) { _, swatch in
          Swatch(color: swatch.color, size: 13, corner: 3)
        }
      }
      HStack(spacing: 4) {
        Text(theme.name.replacingOccurrences(of: "_", with: " ").capitalized)
          .font(.callout.weight(.medium))
          .lineLimit(1)
        Spacer(minLength: 0)
        if current { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
      }
    }
    .padding(10)
    .frame(width: 168)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
      .strokeBorder(current ? Color.accentColor : (hovering ? Color.secondary.opacity(0.5) : Color.secondary.opacity(0.2)),
                    lineWidth: current ? 2 : 1))
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .help(theme.title ?? theme.name)
  }
}

/// The design tokens, each with its control and Reset to theme.
private struct TokenGrid: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Tokens").font(.headline)
        Text("Each one sets several bar values together").font(.callout).foregroundStyle(.secondary)
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
        ForEach(StyleToken.allCases) { token in
          TokenCard(token: token)
        }
      }
    }
  }
}

private struct TokenCard: View {
  @EnvironmentObject var model: AppModel
  let token: StyleToken

  var body: some View {
    let matches = model.tokenMatchesTheme(token)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Text(token.title).font(.body.weight(.semibold))
        TagLabel(text: matches ? "Theme" : "Custom", tint: matches ? .secondary : .accentColor)
        Spacer()
        Button {
          model.resetToken(token)
        } label: {
          Image(systemName: "arrow.uturn.backward")
        }
        .buttonStyle(.borderless)
        .disabled(matches)
        .help("Reset to theme")
      }
      Text(token.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      control
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.7), lineWidth: 0.5))
    .help(token.keys.joined(separator: "\n"))
  }

  @ViewBuilder
  private var control: some View {
    let value = token.value(in: model.state.root)
    switch token.kind {
    case .color:
      ColorWell(color: Binding(get: { value.color ?? .clear }, set: { model.setToken(token, .color($0)) }),
                opacity: false)
    case let .number(range, step, _):
      ValueSlider(value: Binding(get: { value.number ?? range.lowerBound }, set: { model.setToken(token, .number($0)) }),
                  range: range, step: step, width: 190, format: token.format)
    case .font:
      FontMenu(family: Binding(get: { value.text ?? "" }, set: { model.setToken(token, .text($0)) }))
    }
  }
}
