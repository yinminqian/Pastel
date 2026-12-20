//
//  CodesPanel.swift
//  paster
//
//  The panel's Codes tab: verification codes in the shape of whichever style
//  the panel is in — cards in Basic, tiles in Light Strip and Grid, rows in
//  the list styles — so switching tabs changes what is listed and nothing
//  about where or how big it is.
//

import AppKit
import SwiftUI

// MARK: - Look

/// The colour an account is drawn in: one of the app colours, chosen by its
/// name so it is the same at every launch — `hashValue` is not.
enum CodeAccent {
    static func color(for entry: OTPEntry) -> Color {
        let key = (entry.issuer.isEmpty ? entry.name : entry.issuer).lowercased()
        var hash: UInt32 = 5381
        for scalar in key.unicodeScalars { hash = (hash &* 33) &+ scalar.value }
        let palette = AppAccent.palette
        return palette[Int(hash % UInt32(palette.count))]
    }

    /// White on the band unless the colour is too light to carry it, as on
    /// the clipping cards.
    static func foreground(on color: Color) -> Color {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return luminance > 0.8 ? .black.opacity(0.85) : .white
    }

    static func initial(of entry: OTPEntry) -> String {
        ClipVisual.initial(of: entry.issuer.isEmpty ? entry.name : entry.issuer)
    }
}

/// The account's initial on its colour — the code's equivalent of a
/// clipping's kind tile.
struct CodeMonogram: View {
    let entry: OTPEntry
    let side: CGFloat

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = CodeAccent.color(for: entry)
        Text(CodeAccent.initial(of: entry))
            .font(.system(size: side * 0.46, weight: .semibold))
            .foregroundStyle(accent)
            .frame(width: side, height: side)
            .background(accent.opacity(scheme == .dark ? 0.3 : 0.16),
                        in: .rect(cornerRadius: side * 0.24, style: .continuous))
    }
}

/// How long the code has left, as a draining ring and, where there is room,
/// the seconds. Orange for the last five, when it is safer to wait for the
/// next one.
struct CodeCountdown: View {
    let remaining: Int
    let period: Int
    var size: CGFloat = 13
    var showsSeconds = true
    /// Drawn in this one colour, for the card's coloured band, where the
    /// accent and orange would not read.
    var onColor: Color? = nil

    var body: some View {
        let tint = onColor ?? (remaining <= 5 ? Color.orange : PanelPalette.accent)
        HStack(spacing: 5) {
            ZStack {
                Circle().stroke(onColor.map { AnyShapeStyle($0.opacity(0.35)) } ?? AnyShapeStyle(.quaternary),
                                lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(remaining) / CGFloat(max(period, 1)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: size, height: size)
            if showsSeconds {
                Text(Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .narrow)))
                    .monospacedDigit()
                    .foregroundStyle(onColor.map { AnyShapeStyle($0) }
                                     ?? (remaining <= 5 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Changes in \(remaining) seconds"))
    }
}

/// The digits, or as many dots until the code is revealed.
struct CodeDigits: View {
    let entry: OTPEntry
    let isRevealed: Bool
    let date: Date
    let size: CGFloat

    var body: some View {
        let code = isRevealed ? TOTP.code(for: entry, at: date) : nil
        let expiring = TOTP.secondsRemaining(for: entry, at: date) <= 5
        Text(code.map(TOTP.grouped) ?? TOTP.masked(digits: entry.digits))
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .foregroundStyle(code == nil
                             ? AnyShapeStyle(.tertiary)
                             : expiring ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .contentTransition(.numericText())
            .animation(.easeOut(duration: 0.2), value: code)
    }
}

/// What a code item shows besides its account.
struct CodeItemState: Equatable {
    var isSelected: Bool
    var isKey: Bool
    var isHovered: Bool
    /// Shown in full rather than as dots: only after its eye is clicked.
    var isRevealed: Bool
    var quickPasteDigit: Int?
}

/// What a code item can ask the panel to do.
struct CodeActions {
    var paste: (OTPEntry) -> Void
    var copy: (OTPEntry) -> Void
    var select: (OTPEntry) -> Void
    /// Shows or hides one code — after Touch ID, the first time since the
    /// panel opened.
    var toggleReveal: (OTPEntry) -> Void
    var manage: () -> Void
}

// MARK: - Board

/// The Codes tab's content area, in the shape of the panel's style. Sized and
/// placed exactly as that style's clipping list is, by the same metrics.
struct CodesBoard: View {
    enum Shape {
        /// Basic: large cards along the bottom.
        case cards
        /// Light Strip: small tiles in one row.
        case strip
        case grid
        case list(ListMetrics)
        /// Command Palette: the list beside the selected code, large.
        case palette
    }

    let shape: Shape
    let entries: [OTPEntry]
    let totalCount: Int
    let selection: UUID?
    /// The codes whose eye is open. Every other code is dots.
    let revealed: Set<UUID>
    let isSearching: Bool
    let presentation: PanelPresentation
    let actions: CodeActions

    var body: some View {
        if entries.isEmpty {
            empty
        } else {
            // Every second, on the second, for the countdowns — which show
            // whether or not the code does: how long is left is no secret.
            TimelineView(.periodic(from: Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down)),
                                   by: 1)) { context in
                layout(date: context.date)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: isSearching ? "magnifyingglass" : "lock.shield")
                .font(.system(size: 30))
            if isSearching || totalCount > 0 {
                Text("No matches").font(.body)
            } else {
                Text("No verification codes yet").font(.body)
                Button("Add Code…", action: actions.manage)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func layout(date: Date) -> some View {
        switch shape {
        case .cards: cards(date: date)
        case .strip: strip(date: date)
        case .grid: grid(date: date)
        case .list(let metrics): list(metrics, date: date)
        case .palette:
            HStack(spacing: 0) {
                list(.palette, date: date, selectsBeforePasting: true)
                    .frame(width: 440)
                Rectangle().fill(.separator).frame(width: 0.5)
                let shown = entries.first(where: { $0.id == selection }) ?? entries[0]
                CodePreview(entry: shown, isRevealed: revealed.contains(shown.id),
                            date: date, actions: actions)
            }
        }
    }

    private func state(_ entry: OTPEntry, index: Int, isHovered: Bool) -> CodeItemState {
        CodeItemState(isSelected: entry.id == selection,
                      isKey: presentation.isKeyWindow,
                      isHovered: isHovered,
                      isRevealed: revealed.contains(entry.id),
                      quickPasteDigit: presentation.isCommandHeld && index < 9 ? index + 1 : nil)
    }

    /// Basic: the clipping row's geometry, ring room and all — see `ClipRow`.
    private func cards(date: Date) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PanelMetrics.cardGap - ClipRow.ringRoom * 2) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            CodeItem(entry: entry, actions: actions,
                                     isRevealed: revealed.contains(entry.id)) { isHovered in
                                CodeCardFace(entry: entry, state: state(entry, index: index, isHovered: isHovered),
                                             date: date, onToggleReveal: { actions.toggleReveal(entry) })
                            }
                            .padding(ClipRow.ringRoom)
                            .id(entry.id)
                        }
                        AddCodeCard(action: actions.manage)
                            .padding(ClipRow.ringRoom)
                    }
                    .padding(.horizontal, PanelMetrics.rowInset - ClipRow.ringRoom)
                }
                .onChange(of: selection) { _, id in scroll(proxy, to: id) }
            }
            .frame(height: ClipRow.height)
            .padding(.top, PanelMetrics.cardTopGap - ClipRow.ringRoom)
            Spacer(minLength: 0)
        }
    }

    private func strip(date: Date) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LightStripMetrics.tileGap) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        CodeItem(entry: entry, actions: actions,
                                 isRevealed: revealed.contains(entry.id)) { isHovered in
                            CodeTileFace(entry: entry, state: state(entry, index: index, isHovered: isHovered),
                                         date: date, size: LightStripMetrics.tile,
                                         padding: LightStripMetrics.tilePadding,
                                         radius: LightStripMetrics.tileRadius, onToggleReveal: { actions.toggleReveal(entry) })
                        }
                        .id(entry.id)
                    }
                    AddCodeTile(size: LightStripMetrics.tile, radius: LightStripMetrics.tileRadius,
                                action: actions.manage)
                }
                .padding(.horizontal, LightStripMetrics.rowInset)
            }
            .onChange(of: selection) { _, id in scroll(proxy, to: id) }
        }
        .frame(height: LightStripMetrics.tile.height)
        .padding(.vertical, LightStripMetrics.verticalPadding)
    }

    private func grid(date: Date) -> some View {
        let side = GridMetrics.tile
        let columns = Array(repeating: GridItem(.fixed(side), spacing: GridMetrics.gap),
                            count: GridMetrics.columns)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: GridMetrics.gap) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        CodeItem(entry: entry, actions: actions,
                                 isRevealed: revealed.contains(entry.id)) { isHovered in
                            CodeTileFace(entry: entry, state: state(entry, index: index, isHovered: isHovered),
                                         date: date, size: CGSize(width: side, height: side),
                                         padding: GridMetrics.tilePadding,
                                         radius: GridMetrics.tileRadius, onToggleReveal: { actions.toggleReveal(entry) })
                        }
                        .id(entry.id)
                    }
                    AddCodeTile(size: CGSize(width: side, height: side), radius: GridMetrics.tileRadius,
                                action: actions.manage)
                }
                .padding(GridMetrics.padding)
            }
            .onChange(of: selection) { _, id in scroll(proxy, to: id) }
        }
    }

    private func list(_ metrics: ListMetrics, date: Date, selectsBeforePasting: Bool = false) -> some View {
        let padding = metrics.listPadding
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: metrics.rowGap) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        CodeItem(entry: entry, actions: actions,
                                 isRevealed: revealed.contains(entry.id),
                                 selectsBeforePasting: selectsBeforePasting,
                                 isSelected: entry.id == selection) { isHovered in
                            CodeRowFace(entry: entry, state: state(entry, index: index, isHovered: isHovered),
                                        date: date, metrics: metrics, onToggleReveal: { actions.toggleReveal(entry) })
                        }
                        .frame(height: metrics.rowHeight)
                        .id(entry.id)
                    }
                    AddCodeRow(metrics: metrics, action: actions.manage)
                        .frame(height: metrics.rowHeight)
                }
                .padding(EdgeInsets(top: padding.top, leading: padding.left,
                                    bottom: padding.bottom, trailing: padding.right))
            }
            .onChange(of: selection) { _, id in scroll(proxy, to: id) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: UUID?) {
        guard let id else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
    }
}

// MARK: - Item

/// Every code item goes through this: click to paste — after Touch ID, the
/// first time, and without ever showing the code — the hover, and the
/// context menu. A tap rather than an enclosing `Button`, so the eye inside a
/// face takes its own clicks.
private struct CodeItem<Face: View>: View {
    let entry: OTPEntry
    let actions: CodeActions
    var isRevealed = false
    /// The palette's first click only selects; see `ClipCell`.
    var selectsBeforePasting = false
    var isSelected = false
    @ViewBuilder let face: (Bool) -> Face

    @State private var isHovered = false

    var body: some View {
        face(isHovered)
            .contentShape(.rect)
            .onTapGesture(perform: activate)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Pastes the code into the previous app")
            .accessibilityAction { activate() }
            .contextMenu {
                Button("Paste Code") { actions.paste(entry) }
                Button("Copy Code") { actions.copy(entry) }
                Divider()
                Button(isRevealed ? String(localized: "Hide Code") : String(localized: "Show Code")) {
                    actions.toggleReveal(entry)
                }
                Button("Manage Codes…", action: actions.manage)
            }
    }

    private func activate() {
        if selectsBeforePasting && !isSelected {
            actions.select(entry)
        } else {
            actions.paste(entry)
        }
    }
}

/// The eye: shows one code for reading off the screen, without pasting it,
/// and hides it again.
private struct RevealButton: View {
    let isRevealed: Bool
    let action: () -> Void
    var size: CGFloat = 13

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isRevealed ? "eye.slash" : "eye")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size * 2, height: size * 2)
                .glassEffect(isHovered ? .regular.interactive() : .identity, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(isRevealed ? String(localized: "Hide the code")
                         : String(localized: "Show the code (Touch ID or your password)"))
        .accessibilityLabel(isRevealed ? String(localized: "Hide Code") : String(localized: "Show Code"))
    }
}

// MARK: - Basic card

/// A code as the basic style's square card: the band in the account's
/// colour carrying its name, the code large in the middle, and the time it
/// has left at the foot — the same parts, in the same places, as a clipping's
/// card.
private struct CodeCardFace: View {
    let entry: OTPEntry
    let state: CodeItemState
    let date: Date
    let onToggleReveal: () -> Void

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: PanelMetrics.cardRadius, style: .continuous)
    }

    var body: some View {
        let accent = CodeAccent.color(for: entry)
        let foreground = CodeAccent.foreground(on: accent)
        VStack(spacing: 0) {
            band(accent: accent, foreground: foreground)
            CodeDigits(entry: entry, isRevealed: state.isRevealed, date: date, size: 38)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: PanelMetrics.cardSide, height: PanelMetrics.cardSide)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .clipShape(shape)
        .shadow(color: .black.opacity(PanelMetrics.cardShadowOpacity),
                radius: PanelMetrics.cardShadowRadius, y: PanelMetrics.cardShadowY)
        .overlay {
            if state.isSelected {
                let ring = PanelMetrics.selectionRingWidth
                RoundedRectangle(cornerRadius: PanelMetrics.cardRadius + ring, style: .continuous)
                    .strokeBorder(state.isKey
                                  ? Color(nsColor: .controlAccentColor)
                                  : Color(nsColor: .unemphasizedSelectedContentBackgroundColor),
                                  lineWidth: ring)
                    .padding(-ring)
            }
        }
    }

    private func band(accent: Color, foreground: Color) -> some View {
        VStack(alignment: .leading, spacing: -1) {
            Text(entry.name)
                .font(.system(size: 15, weight: .medium))
            Text(entry.subtitle ?? String(localized: "Verification code"))
                .font(.system(size: 12))
                .opacity(0.75)
        }
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.leading, 12)
        // Clear of the countdown.
        .padding(.trailing, 66)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: PanelMetrics.cardBandHeight)
        .background(accent, in: Rectangle())
        // The time left where a clipping's card has its app icon.
        .overlay(alignment: .trailing) {
            CodeCountdown(remaining: TOTP.secondsRemaining(for: entry, at: date), period: entry.period,
                          size: 14, onColor: foreground)
                .font(.system(size: 13, weight: .medium))
                .padding(.trailing, 12)
        }
    }

    /// What a click does in the middle, as a clipping's measurement is; the
    /// eye at the trailing edge, where ⌘ held puts the quick-paste number.
    private var footer: some View {
        ZStack {
            Text("Click to paste")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            Group {
                if let digit = state.quickPasteDigit {
                    Text("⌘\(digit)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    RevealButton(isRevealed: state.isRevealed, action: onToggleReveal, size: 12)
                        .padding(.trailing, -6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 3)
        .frame(height: PanelMetrics.cardFooterHeight)
    }
}

// MARK: - Tile

/// A code as a tile of the light strip or the grid, laid out as a clipping's
/// tile is: who along the top, the content filling the rest.
private struct CodeTileFace: View {
    let entry: OTPEntry
    let state: CodeItemState
    let date: Date
    let size: CGSize
    let padding: CGFloat
    let radius: CGFloat
    let onToggleReveal: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var isLarge: Bool { size.width >= 180 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            header
            Spacer(minLength: 0)
            CodeDigits(entry: entry, isRevealed: state.isRevealed, date: date, size: isLarge ? 30 : 23)
            if let subtitle = entry.subtitle {
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(padding)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(fill, in: shape)
        .clipShape(shape)
        .overlay {
            if state.isSelected {
                shape.strokeBorder(state.isKey ? PanelPalette.accent : Color.secondary.opacity(0.5), lineWidth: 2)
            } else {
                shape.strokeBorder(PanelPalette.hairline(scheme), lineWidth: 0.5)
            }
        }
    }

    private var fill: Color {
        if state.isSelected && state.isKey { return PanelPalette.selection(scheme) }
        return state.isHovered ? PanelPalette.tileHover(scheme) : PanelPalette.tile(scheme)
    }

    private var header: some View {
        HStack(spacing: 6) {
            CodeMonogram(entry: entry, side: isLarge ? 18 : 16)
            Text(entry.name)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 2)
            if let digit = state.quickPasteDigit {
                Text("⌘\(digit)").font(.system(size: 12.5, weight: .semibold).monospacedDigit())
            } else {
                CodeCountdown(remaining: TOTP.secondsRemaining(for: entry, at: date), period: entry.period,
                              size: 12, showsSeconds: isLarge)
                    .font(.system(size: 12.5))
                RevealButton(isRevealed: state.isRevealed, action: onToggleReveal, size: 11.5)
                    .padding(-5)
            }
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - List row

/// A code as a row of the list styles: the monogram where a clipping's kind
/// tile goes, the name, and the code at the trailing edge where it lines up
/// down the column.
private struct CodeRowFace: View {
    let entry: OTPEntry
    let state: CodeItemState
    let date: Date
    let metrics: ListMetrics
    let onToggleReveal: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: metrics.iconGap) {
            CodeMonogram(entry: entry, side: metrics.iconSide)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.system(size: PanelType.body))
                    .lineLimit(1)
                if metrics.twoLine, let subtitle = entry.subtitle {
                    Text(subtitle)
                        .font(.system(size: PanelType.meta))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, metrics.rowPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background, in: .rect(cornerRadius: metrics.rowRadius, style: .continuous))
    }

    private var background: Color {
        if state.isSelected {
            return state.isKey ? PanelPalette.selection(scheme) : PanelPalette.hover(scheme).opacity(2)
        }
        return state.isHovered ? PanelPalette.hover(scheme) : .clear
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            CodeCountdown(remaining: TOTP.secondsRemaining(for: entry, at: date), period: entry.period,
                          size: 12, showsSeconds: false)
            CodeDigits(entry: entry, isRevealed: state.isRevealed, date: date,
                       size: metrics.twoLine ? 19 : 16)
                .fixedSize()
            RevealButton(isRevealed: state.isRevealed, action: onToggleReveal, size: 12)
            if let digit = state.quickPasteDigit {
                Text("⌘\(digit)")
                    .font(.system(size: PanelType.caption, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if state.isSelected {
                Image(systemName: "return")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(state.isKey ? AnyShapeStyle(PanelPalette.accent) : AnyShapeStyle(.tertiary))
            }
        }
    }
}

// MARK: - Palette preview

/// The selected code at full size beside the palette's list, where a
/// clipping's preview goes.
private struct CodePreview: View {
    let entry: OTPEntry
    let isRevealed: Bool
    let date: Date
    let actions: CodeActions

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            CodeMonogram(entry: entry, side: 56)
            VStack(spacing: 3) {
                Text(entry.name).font(.system(size: 20, weight: .semibold))
                if let subtitle = entry.subtitle {
                    Text(subtitle).font(.system(size: PanelType.body)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            CodeDigits(entry: entry, isRevealed: isRevealed, date: date, size: 52)
                .padding(.top, 6)
            HStack(spacing: 12) {
                CodeCountdown(remaining: TOTP.secondsRemaining(for: entry, at: date), period: entry.period,
                              size: 16)
                    .font(.system(size: PanelType.body))
                Button { actions.toggleReveal(entry) } label: {
                    Label(isRevealed ? String(localized: "Hide Code") : String(localized: "Show Code"),
                          systemImage: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Copy") { actions.copy(entry) }
                    .buttonStyle(.glass)
                Button("Paste") { actions.paste(entry) }
                    .buttonStyle(.glassProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PanelPalette.inset(scheme), in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
    }
}

/// The palette's foot while it lists codes: how many, and the keys that apply.
struct CodesPaletteFooter: View {
    let total: Int

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(PanelPalette.accent).frame(width: 7, height: 7)
                Text("\(total) codes")
            }
            .foregroundStyle(.secondary)
            Spacer()
            hint("↩", "Paste")
            hint("⌘1–9", "Quick")
        }
        .font(.system(size: PanelType.caption))
        .padding(.horizontal, 22)
        .frame(height: 48)
    }

    private func hint(_ keys: String, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(.fill.tertiary, in: .rect(cornerRadius: 5, style: .continuous))
            Text(label).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Adding

/// The last item of every layout: adding an account, which opens the Codes
/// pane in Settings — see `CodesSettings` for why not here.
private struct AddCodeCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 26, weight: .medium))
                Text("Add Code")
                    .font(.system(size: 15, weight: .medium))
                Text("From a QR code or a setup key")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.secondary)
            .frame(width: PanelMetrics.cardSide, height: PanelMetrics.cardSide)
            .background(.fill.tertiary,
                        in: .rect(cornerRadius: PanelMetrics.cardRadius, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Opens Settings")
    }
}

private struct AddCodeTile: View {
    let size: CGSize
    let radius: CGFloat
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                Text("Add Code")
                    .font(.system(size: PanelType.caption, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .frame(width: size.width, height: size.height)
            .background(isHovered ? PanelPalette.hover(scheme) : .clear, in: shape)
            .overlay {
                shape.strokeBorder(PanelPalette.hairline(scheme),
                                   style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Opens Settings")
    }
}

private struct AddCodeRow: View {
    let metrics: ListMetrics
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.iconGap) {
                Image(systemName: "plus")
                    .font(.system(size: metrics.iconSide * 0.4, weight: .medium))
                    .frame(width: metrics.iconSide, height: metrics.iconSide)
                    .overlay {
                        RoundedRectangle(cornerRadius: metrics.iconSide * 0.24, style: .continuous)
                            .strokeBorder(PanelPalette.hairline(scheme),
                                          style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                Text("Add Code…")
                    .font(.system(size: PanelType.body))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, metrics.rowPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isHovered ? PanelPalette.hover(scheme) : .clear,
                        in: .rect(cornerRadius: metrics.rowRadius, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Opens Settings")
    }
}
