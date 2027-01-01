import SwiftUI
import YojamCore

struct PickerContentView: View {
    let url: URL
    let entries: [BrowserEntry]
    @State var selectedIndex: Int
    let metrics: PickerMetrics
    var matchReason: String?
    @ObservedObject var queue: PickerQueue
    let onSelect: (BrowserEntry) -> Void
    let onCopy: () -> Void
    let onDismiss: () -> Void
    @FocusState private var isFocused: Bool
    /// Where the pointer was when the picker appeared or an arrow key moved the
    /// selection. A browser can end up under a resting pointer, so only a
    /// pointer that has moved selects one.
    @State private var restingPointer = NSEvent.mouseLocation
    // P10: Capture usage count at init to avoid UserDefaults read in body
    private let showKeyboardLegend: Bool

    init(url: URL, entries: [BrowserEntry], selectedIndex: Int, metrics: PickerMetrics,
         matchReason: String? = nil,
         queue: PickerQueue,
         onSelect: @escaping (BrowserEntry) -> Void,
         onCopy: @escaping () -> Void,
         onDismiss: @escaping () -> Void) {
        self.url = url; self.entries = entries
        self._selectedIndex = State(initialValue: selectedIndex)
        self.metrics = metrics; self.matchReason = matchReason
        self.queue = queue
        self.onSelect = onSelect; self.onCopy = onCopy; self.onDismiss = onDismiss
        self.showKeyboardLegend = UserDefaults.standard.integer(forKey: "pickerUsageCount") < 10
    }

    private static let selectionColor = Color.white.opacity(0.15)

    var body: some View {
        VStack(spacing: 6) {
            if metrics.layout.isVertical { list } else { row }

            // Match reason badge
            if let reason = matchReason {
                Text(reason)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(Theme.accent.opacity(0.8))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.08))
                    .clipShape(Capsule())
            }

            // Selection-aware hint
            if let entry = entries[safe: selectedIndex] {
                Text(HelpText.Picker.selectionHint(browserName: entry.fullDisplayName, index: selectedIndex))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .animation(.easeInOut(duration: 0.12), value: selectedIndex)
            }

            HStack(spacing: 6) {
                Text(url.absoluteString)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
                ThemeIconButton(systemName: "doc.on.doc", help: HelpText.Picker.copyURL, action: onCopy)
                    .accessibilityLabel("Copy URL")
                    .fixedSize()
                if !queue.waiting.isEmpty {
                    Text("+\(queue.waiting.count) more")
                        .fontWeight(.medium)
                        .fixedSize()
                        .accessibilityLabel(
                            queue.waiting.count == 1
                                ? "1 more link is waiting"
                                : "\(queue.waiting.count) more links are waiting")
                }
            }
            .font(.system(size: 10))
            .lineLimit(1)

            // Keyboard shortcut legend (shown for first 10 uses)
            if showKeyboardLegend {
                HStack(spacing: 12) {
                    ThemeShortcutChip(key: "1\u{2013}9", action: "choose")
                    ThemeShortcutChip(key: "\u{21B5}", action: "open")
                    ThemeShortcutChip(key: "\u{2318}C", action: "copy")
                    ThemeShortcutChip(key: "esc", action: "cancel")
                }
                .padding(.top, 2)
            }
        }
        .padding(PickerMetrics.padding)
        .frame(width: metrics.width)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) { selectCurrent(); return .handled }
        .onKeyPress(.space) { selectCurrent(); return .handled }
        .onKeyPress(.escape) { onDismiss(); return .handled }
        .onKeyPress(phases: .down) { press in
            if press.modifiers.contains(.command)
                && press.characters == "c" {
                onCopy(); return .handled
            }
            if press.modifiers.isEmpty,
               let digit = press.characters.first?.wholeNumberValue,
               digit >= 1 && digit <= 9 {
                select(digit - 1); return .handled
            }
            return .ignored
        }
    }

    // MARK: - Browsers

    private var row: some View {
        HStack(spacing: metrics.spacing) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                item(index) {
                    VStack(spacing: 2) {
                        badge(index)
                        PickerIconView(
                            entry: entry, isSelected: index == selectedIndex,
                            size: metrics.iconSize)
                        Text(entry.displayName)
                            .font(.system(size: metrics.isSmall ? 9 : 10))
                            .foregroundStyle(index == selectedIndex ? .primary : .secondary)
                            .lineLimit(1)
                            .padding(.top, metrics.isSmall ? 0 : 2)
                    }
                    .frame(width: metrics.itemLength)
                }
            }
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: metrics.spacing) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        item(index) {
                            HStack(spacing: metrics.isSmall ? 6 : 10) {
                                PickerIconView(
                                    entry: entry, isSelected: index == selectedIndex,
                                    size: metrics.iconSize)
                                Text(entry.fullDisplayName)
                                    .font(.system(size: metrics.isSmall ? 12 : 13))
                                    .lineLimit(1)
                                Spacer()
                                badge(index)
                            }
                            .padding(.horizontal, metrics.isSmall ? 6 : 8)
                            .frame(height: metrics.itemLength)
                            .background(
                                RoundedRectangle(cornerRadius: metrics.isSmall ? 4 : 6)
                                    .fill(index == selectedIndex ? Self.selectionColor : .clear)
                            )
                        }
                    }
                }
            }
            .frame(height: metrics.listHeight)
            .onAppear { scroll(proxy, anchor: .center) }
            .onChange(of: selectedIndex) {
                // The list must not move away under a pointer that selects.
                if NSEvent.mouseLocation == restingPointer { scroll(proxy) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, anchor: UnitPoint? = nil) {
        guard let entry = entries[safe: selectedIndex] else { return }
        proxy.scrollTo(entry.id, anchor: anchor)
    }

    private func badge(_ index: Int) -> some View {
        Text(index < 9 ? "\(index + 1)" : " ")
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.tertiary)
    }

    private func item(_ index: Int, @ViewBuilder content: () -> some View) -> some View {
        content()
            .contentShape(Rectangle())
            .onTapGesture { select(index) }
            .onContinuousHover { phase in
                guard case .active = phase, selectedIndex != index,
                      NSEvent.mouseLocation != restingPointer else { return }
                selectedIndex = index
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entries[index].fullDisplayName)
            .accessibilityHint(index < 9 ? "Press \(index + 1) or Return to open" : "Press Return to open")
            .accessibilityAddTraits(index == selectedIndex ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(index) }
    }

    // MARK: - Navigation

    private func move(_ delta: Int) {
        let newIndex = selectedIndex + delta
        guard entries.indices.contains(newIndex) else { return }
        restingPointer = NSEvent.mouseLocation
        selectedIndex = newIndex
    }

    private func selectCurrent() {
        guard entries.indices.contains(selectedIndex) else { return }
        onSelect(entries[selectedIndex])
    }

    private func select(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        selectedIndex = index
        selectCurrent()
    }
}

struct PickerIconView: View {
    let entry: BrowserEntry
    let isSelected: Bool
    let size: CGFloat

    private static let sharedIconResolver = IconResolver.shared

    // Desaturate the resolved app icon when the entry will launch in
    // private/incognito mode and the user has not provided a custom icon
    // to distinguish it. A custom icon is treated as the user's own signal
    // and left untouched.
    private var dimForPrivateMode: Bool {
        entry.openInPrivateWindow && entry.customIconData == nil
    }

    var body: some View {
        let image: NSImage = {
            if let data = entry.customIconData, let img = NSImage(data: data) { return img }
            return Self.sharedIconResolver.icon(forBundleIdentifier: entry.bundleIdentifier)
        }()
        Image(nsImage: image)
            .resizable().frame(width: size, height: size)
            .saturation(dimForPrivateMode ? 0 : 1)
            .opacity(dimForPrivateMode ? 0.65 : 1)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.2)
                    .strokeBorder(
                        Color.white.opacity(0.6),
                        lineWidth: isSelected ? 2 : 0)
            )
            .scaleEffect(isSelected ? 1.08 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isSelected)
    }
}
