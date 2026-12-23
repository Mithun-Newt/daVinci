import AppKit
import SwiftUI

/// A sub-page pushed from a pane's detail column. The id identifies the page
/// in the navigation history; the title becomes the toolbar title.
struct SettingsSubpage: Identifiable {
    let id: String
    let title: String
    let content: AnyView
}

/// The action a `SettingsNavigationRow` uses to push its destination. The
/// default value is inert and the action is set on the main actor by
/// `SettingsView`, so the unchecked conformance is limited to that constant.
struct SettingsPushAction: @unchecked Sendable {
    let push: (SettingsSubpage) -> Void

    func callAsFunction(_ subpage: SettingsSubpage) {
        push(subpage)
    }
}

private struct SettingsPushKey: EnvironmentKey {
    static let defaultValue = SettingsPushAction { _ in }
}

extension EnvironmentValues {
    var settingsPush: SettingsPushAction {
        get { self[SettingsPushKey.self] }
        set { self[SettingsPushKey.self] = newValue }
    }
}

/// A grouped section with a 13 pt semibold header in the label colour, an
/// optional one-line subtitle, an optional trailing header accessory and an
/// optional footer note. It is a native `Section`, so the grouped form still
/// draws the measured card.
struct SettingsSection<Content: View, Accessory: View, Footer: View>: View {
    let title: String
    var subtitle: String?
    var titleSuffix: String?
    @ViewBuilder var content: Content
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var footer: Footer

    init(
        _ title: String,
        subtitle: String? = nil,
        titleSuffix: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.subtitle = subtitle
        self.titleSuffix = titleSuffix
        self.content = content()
        self.accessory = accessory()
        self.footer = footer()
    }

    var body: some View {
        Section {
            content
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.s) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.xs) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if let titleSuffix {
                            Text("\u{2014} \(titleSuffix)")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                accessory
            }
            .textCase(nil)
        } footer: {
            footer
        }
    }
}

extension SettingsSection where Accessory == EmptyView, Footer == EmptyView {
    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(
            title,
            subtitle: subtitle,
            content: content,
            accessory: { EmptyView() },
            footer: { EmptyView() }
        )
    }
}

extension SettingsSection where Footer == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        titleSuffix: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(
            title,
            subtitle: subtitle,
            titleSuffix: titleSuffix,
            content: content,
            accessory: accessory,
            footer: { EmptyView() }
        )
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.init(
            title,
            subtitle: subtitle,
            content: content,
            accessory: { EmptyView() },
            footer: footer
        )
    }
}

/// A section that carries a field above the first card and a note below it.
/// The field is a clear-background row inset to the cards' outer edges, so
/// the native search field sits on the content background at exactly the
/// card width, without the extra inset a section header adds.
struct SettingsFieldSection<Field: View, Footer: View>: View {
    @ViewBuilder var field: Field
    @ViewBuilder var footer: Footer

    var body: some View {
        // The field and its note live in the section footer, which the grouped
        // form lays out at the cards' outer width and draws no card around.
        // A header would add one row-text inset on each side and leave the
        // field narrower than the cards.
        Section {
            EmptyView()
        } footer: {
            VStack(alignment: .leading, spacing: DesignTokens.Space.s) {
                field
                footer
            }
            .textCase(nil)
        }
    }
}

/// The `info.circle` help button. It opens one native popover with a
/// sentence, the same control the native Settings uses for an explanation
/// that would crowd the row.
struct SettingsHelpButton: View {
    let text: String

    var body: some View {
        SettingsInfoButton(label: "More information") {
            Text(text)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: DesignTokens.Settings.helpPopoverWidth, alignment: .leading)
        }
    }
}

/// The kit's `info.circle` button and popover. A help sentence passes `Text`;
/// a row that shows live facts passes its own content, so every pane uses the
/// same glyph, hit area and popover instead of copying the button. Every
/// Settings info button is this one control at the same size and tone.
struct SettingsInfoButton<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    @State private var showsPopover = false

    var body: some View {
        Button {
            showsPopover.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: DesignTokens.Settings.infoSymbol))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            content
                .padding(DesignTokens.Space.l)
        }
    }
}

/// The pressed fill for the chevron button. Hover is drawn by the button's
/// own label; press adds one stronger step, both circular.
private struct SettingsChevronPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(
                        configuration.isPressed
                            ? Color(nsColor: DesignTokens.Settings.chevronPressed)
                            : Color.clear
                    )
            }
    }
}

/// The only interactive part of a navigation row: a circular chevron button.
/// The title, detail and leading icon are plain content, so neither the row
/// nor its label reacts to the pointer. The button is focusable, Space and
/// Return activate it, and VoiceOver reads it as "Open <title>".
struct SettingsChevronButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: DesignTokens.Settings.chevronGlyph))
                .foregroundStyle(.secondary)
                .frame(
                    width: DesignTokens.Settings.chevronTarget,
                    height: DesignTokens.Settings.chevronTarget
                )
                .background {
                    Circle()
                        .fill(
                            hovering
                                ? Color(nsColor: DesignTokens.Settings.chevronHover)
                                : Color.clear
                        )
                }
                .contentShape(Circle())
        }
        .buttonStyle(SettingsChevronPressStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel("Open \(title)")
        .help("Open \(title)")
    }
}

/// A row that pushes a sub-page inside the detail column. Only the trailing
/// chevron is a button; Back and Forward include the sub-page, and the
/// toolbar title follows it.
struct SettingsNavigationRow<Destination: View>: View {
    let title: String
    var detail: String?
    var icon: String?
    var leading: AnyView?
    @ViewBuilder var destination: Destination
    @Environment(\.settingsPush) private var push

    init(
        _ title: String,
        detail: String? = nil,
        icon: String? = nil,
        leading: AnyView? = nil,
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.leading = leading
        self.destination = destination()
    }

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            if let leading {
                leading
                    .accessibilityHidden(true)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: DesignTokens.Icon.settingsTile))
                    .foregroundStyle(.secondary)
                    .frame(width: DesignTokens.Settings.helpSymbol)
                    .accessibilityHidden(true)
            }
            SettingsRowLabel(title, detail: detail)
            Spacer(minLength: 0)
            SettingsChevronButton(title: title) {
                push(
                    SettingsSubpage(
                        id: title,
                        title: title,
                        content: AnyView(destination)
                    )
                )
            }
        }
        .accessibilityValue(detail ?? "")
        .settingsRowChrome(twoLine: detail != nil)
    }
}

/// A row of selectable tiles with a caption under each, the native Settings
/// appearance picker. A group may carry a title, and a divider separates two
/// groups. The selected tile has a ring with a gap and a bold caption.
struct SettingsTilePicker<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var symbol: String?
        var preview: AnyView?

        var id: Value { value }

        init(value: Value, title: String, symbol: String? = nil, preview: AnyView? = nil) {
            self.value = value
            self.title = title
            self.symbol = symbol
            self.preview = preview
        }
    }

    struct Group: Identifiable {
        let id: Int
        var title: String?
        var options: [Option]

        init(id: Int = 0, title: String? = nil, options: [Option]) {
            self.id = id
            self.title = title
            self.options = options
        }
    }

    @Binding var selection: Value
    let groups: [Group]
    var tileWidth = DesignTokens.Settings.pickerTileWidth
    var tileHeight = DesignTokens.Settings.pickerTileHeight
    @Environment(\.settingsSurface) private var surface

    init(
        selection: Binding<Value>,
        groups: [Group],
        tileWidth: CGFloat = DesignTokens.Settings.pickerTileWidth,
        tileHeight: CGFloat = DesignTokens.Settings.pickerTileHeight
    ) {
        _selection = selection
        self.groups = groups
        self.tileWidth = tileWidth
        self.tileHeight = tileHeight
    }

    init(
        selection: Binding<Value>,
        options: [Option],
        tileWidth: CGFloat = DesignTokens.Settings.pickerTileWidth,
        tileHeight: CGFloat = DesignTokens.Settings.pickerTileHeight
    ) {
        self.init(
            selection: selection,
            groups: [Group(options: options)],
            tileWidth: tileWidth,
            tileHeight: tileHeight
        )
    }

    private var orderedOptions: [Option] { groups.flatMap(\.options) }

    var body: some View {
        HStack(alignment: .top, spacing: DesignTokens.Settings.pickerGroupGap) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 {
                    Divider()
                        .frame(
                            height: tileHeight
                                + DesignTokens.Settings.pickerCaptionGap
                                + DesignTokens.Height.row
                                + DesignTokens.Settings.pickerLabelGap
                        )
                }
                VStack(alignment: .leading, spacing: DesignTokens.Settings.pickerLabelGap) {
                    if let title = group.title {
                        Text(title)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: DesignTokens.Settings.pickerTileGap) {
                        ForEach(group.options) { option in
                            tile(option)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(group.title ?? "Choices")
            }
        }
        .onMoveCommand(perform: move)
    }

    private func tile(_ option: Option) -> some View {
        Button {
            selection = option.value
        } label: {
            VStack(spacing: DesignTokens.Settings.pickerCaptionGap) {
                preview(option)
                Text(option.title)
                    .font(.body.weight(selection == option.value ? .semibold : .regular))
                    .foregroundStyle(selection == option.value ? .primary : .secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: tileWidth)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selection == option.value ? [.isSelected] : [])
    }

    @ViewBuilder private func preview(_ option: Option) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: DesignTokens.Settings.pickerTileRadius,
            style: .continuous
        )
        if let preview = option.preview {
            preview
                .frame(width: tileWidth, height: tileHeight)
                .clipShape(shape)
                .overlay { selectionRing(option) }
        } else {
            shape
                .fill(surface.field)
                .frame(width: tileWidth, height: tileHeight)
                .overlay {
                    if let symbol = option.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: DesignTokens.Settings.statusHeaderIcon))
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay { selectionRing(option) }
        }
    }

    @ViewBuilder private func selectionRing(_ option: Option) -> some View {
        if selection == option.value {
            RoundedRectangle(
                cornerRadius: DesignTokens.Settings.pickerTileRadius
                    + DesignTokens.Settings.pickerRingGap
                    + DesignTokens.Settings.pickerRingWidth,
                style: .continuous
            )
            .strokeBorder(
                Color(nsColor: DesignTokens.Settings.pickerRing(dark: surface.dark)),
                lineWidth: DesignTokens.Settings.pickerRingWidth
            )
            .padding(-(DesignTokens.Settings.pickerRingGap + DesignTokens.Settings.pickerRingWidth))
        }
    }

    private func move(_ direction: MoveCommandDirection) {
        let options = orderedOptions
        guard !options.isEmpty else { return }
        let current = options.firstIndex { $0.value == selection } ?? 0
        let step: Int
        switch direction {
        case .left, .up: step = -1
        case .right, .down: step = 1
        default: return
        }
        let next = current + step
        guard options.indices.contains(next) else { return }
        selection = options[next].value
    }
}

/// A native segmented picker whose segments are an icon and a title, the
/// Settings convention for a small set of exclusive choices. The control is
/// AppKit's own `NSSegmentedControl` at the large size, and its selection uses
/// the window's graphite control tint so it never reads as the accent blue.
struct SettingsIconSegmented<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        let symbol: String

        var id: Value { value }
    }

    @Binding var selection: Value
    let options: [Option]

    var body: some View {
        SettingsSegmentedControl(
            titles: options.map(\.title),
            symbols: options.map(\.symbol),
            selectedIndex: Binding(
                get: { options.firstIndex { $0.value == selection } ?? -1 },
                set: { index in
                    guard options.indices.contains(index) else { return }
                    selection = options[index].value
                }
            )
        )
        // SwiftUI passes its environment control size to a hosted AppKit
        // control and would force `.regular` back after `makeNSView` set the
        // large size, so both sides ask for large.
        .controlSize(.large)
    }
}

struct SettingsSegmentedControl: NSViewRepresentable {
    let titles: [String]
    let symbols: [String]
    @Binding var selectedIndex: Int

    /// Builds the one control this picker uses: the automatic segment style at
    /// the large size, a capsule track on macOS 26, the graphite selection and
    /// symbols configured to the control's own text size. The checks call this
    /// directly so they test the control the window really draws.
    static func makeControl(
        titles: [String],
        symbols: [String],
        selectedIndex: Int,
        target: AnyObject?,
        action: Selector?
    ) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: titles,
            trackingMode: .selectOne,
            target: target,
            action: action
        )
        control.segmentStyle = .automatic
        control.controlSize = .large
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            control.borderShape = .capsule
        }
        #endif
        control.selectedSegmentBezelColor = DesignTokens.Settings.controlTint
        let configuration = NSImage.SymbolConfiguration(
            pointSize: NSFont.systemFontSize(for: .large),
            weight: .regular,
            scale: .medium
        )
        for index in titles.indices {
            control.setLabel(titles[index], forSegment: index)
            if index < symbols.count {
                let image = NSImage(
                    systemSymbolName: symbols[index],
                    accessibilityDescription: nil
                )?.withSymbolConfiguration(configuration)
                control.setImage(image, forSegment: index)
                control.setImageScaling(.scaleNone, forSegment: index)
            }
        }
        control.selectedSegment = selectedIndex
        return control
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedIndex: $selectedIndex)
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        Self.makeControl(
            titles: titles,
            symbols: symbols,
            selectedIndex: selectedIndex,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selectedIndex = $selectedIndex
        if control.selectedSegment != selectedIndex {
            control.selectedSegment = selectedIndex
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selectedIndex: Binding<Int>

        init(selectedIndex: Binding<Int>) {
            self.selectedIndex = selectedIndex
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            selectedIndex.wrappedValue = sender.selectedSegment
        }
    }
}

/// The measured 36 × 24 pt copy capsule. It copies the value, swaps to a
/// checkmark for a moment and carries a VoiceOver label.
struct SettingsCopyButton: View {
    let value: String
    var label: String = "Copy"
    /// Aligns the capsule to the row's trailing edge instead of centring it
    /// in its fixed width, for pages that align every trailing control.
    var alignsTrailing = false
    @State private var copied = false

    var body: some View {
        Button {
            copy()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.body)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .frame(
            width: DesignTokens.Settings.copyButtonWidth,
            height: DesignTokens.Settings.copyButtonHeight,
            alignment: alignsTrailing ? .trailing : .center
        )
        .help(label)
        .accessibilityLabel(copied ? "Copied" : label)
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(DesignTokens.Settings.copyFeedback))
            copied = false
        }
    }
}

/// A status row with a 32 pt symbol, an optional badge, a semibold title, a
/// secondary subtitle and a trailing capsule button.
struct SettingsStatusHeaderRow: View {
    let icon: String
    var badge: String?
    let title: String
    var subtitle: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: DesignTokens.Space.m) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(
                    cornerRadius: DesignTokens.Settings.tileRadius,
                    style: .continuous
                )
                .fill(Color(nsColor: DesignTokens.Color.settingsTileDark))
                .frame(
                    width: DesignTokens.Settings.statusHeaderIcon,
                    height: DesignTokens.Settings.statusHeaderIcon
                )
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: DesignTokens.Settings.statusHeaderBadge))
                        .foregroundStyle(Color(nsColor: DesignTokens.Color.settingsTileSymbol))
                }
                if let badge {
                    Image(systemName: badge)
                        .font(.system(size: DesignTokens.Settings.statusHeaderBadge))
                        .foregroundStyle(Color(nsColor: DesignTokens.Color.settingsTileGreen))
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .offset(
                            x: DesignTokens.Space.xxs,
                            y: DesignTokens.Space.xxs
                        )
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(title)
                    .font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonBorderShape(.capsule)
            }
        }
        .settingsRowChrome(twoLine: subtitle != nil)
    }
}

/// The Developer pane's configuration sub-page. It keeps the real file
/// actions and adds the kit's copy button; Back returns to the pane.
struct SettingsConfigurationPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        SettingsForm(model: model) {
            Section("Configuration File") {
                SettingsControlRow(title: "Location", detail: model.fileURL.path) {
                    SettingsCopyButton(
                        value: model.fileURL.path,
                        label: "Copy the configuration file path"
                    )
                }
                SettingsControlRow(
                    title: "config.toml",
                    detail: "Hand edits apply live. A line that can't be used is reported in this window."
                ) {
                    HStack(spacing: DesignTokens.Space.m) {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.fileURL])
                        }
                        .buttonBorderShape(.capsule)
                        Button("Open") {
                            NSWorkspace.shared.open(model.fileURL)
                        }
                        .buttonBorderShape(.capsule)
                    }
                }
            }
        }
    }
}
