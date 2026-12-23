import AppKit
import SwiftUI

/// The grouped content every Settings pane uses. The window supplies the
/// background material; the form only draws the rounded cards. A save or file
/// error is repeated at the bottom so a rejected edit is never silent.
struct SettingsForm<Content: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var content: Content

    var body: some View {
        SettingsFormLayout {
            content
            if let error = model.saveError ?? model.externalError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityLabel("Settings error: \(error)")
                }
            }
        }
    }
}

/// A pane whose content has no settings model of its own, such as Server. It
/// shares the exact form, card tone, row insets and margins with every other
/// pane, so the same element measures the same on every page.
struct SettingsStaticForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        SettingsFormLayout {
            content
        }
    }
}

/// The one grouped form recipe. Every pane reaches it through `SettingsForm`
/// or `SettingsStaticForm`; the row background and insets live here so a page
/// cannot drift from the measured card and row metrics.
private struct SettingsFormLayout<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.settingsSurface) private var surface

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(surface.content)
        .contentMargins(.top, -DesignTokens.Settings.formTopCorrection, for: .scrollContent)
        .contentMargins(.horizontal, 0, for: .scrollContent)
    }
}

/// A row title with an optional one-line explanation beneath it.
struct SettingsRowLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
            if let detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A note under a card, in the secondary caption style, optionally led by an
/// `info.circle` glyph.
struct SettingsFooterNote: View {
    let text: String
    let icon: String?

    init(_ text: String, icon: String? = nil) {
        self.text = text
        self.icon = icon
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.xs) {
            if let icon {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row's card fill, height and insets. SwiftUI only honours the card
/// background on a row view itself, so every kit row applies it here and no
/// pane can drift. The label block is raised to the measured 25 pt (one line)
/// or 31 pt (two lines), then the system's 10 pt inset is reduced to 7 so the
/// row lands on the target's 39 pt or 45 pt.
private struct SettingsRowChrome: ViewModifier {
    let twoLine: Bool
    @Environment(\.settingsSurface) private var surface

    func body(content: Content) -> some View {
        content
            .frame(
                minHeight: twoLine
                    ? DesignTokens.Settings.rowContentHeightTwoLine
                    : DesignTokens.Settings.rowContentHeight
            )
            .padding(
                .vertical,
                DesignTokens.Settings.rowInsetVertical - DesignTokens.Settings.systemRowInsetVertical
            )
            .listRowBackground(surface.card)
    }
}

extension View {
    func settingsRowChrome(twoLine: Bool = false) -> some View {
        modifier(SettingsRowChrome(twoLine: twoLine))
    }
}

/// The centered switch row. The native switch sits on the row's centre line,
/// not on the title's first line, which is how a native two-line setting row
/// aligns its trailing control.
private struct SettingsCenteredSwitch: ToggleStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Space.m) {
            configuration.label
            Spacer(minLength: DesignTokens.Space.m)
            Toggle("", isOn: configuration.$isOn)
                .toggleStyle(.switch)
                .tint(tint)
                .labelsHidden()
                .accessibilityHidden(true)
        }
    }
}

/// A system switch bound to one of the plain on/off settings.
struct SettingsToggle: View {
    @ObservedObject var model: SettingsModel
    let flag: BoolSetting
    let title: String
    var detail: String?
    @Environment(\.settingsSurface) private var surface

    var body: some View {
        Toggle(isOn: Binding(
            get: { model[keyPath: flag.model] },
            set: { model[keyPath: flag.model] = $0; model.commit(flag) }
        )) {
            SettingsRowLabel(title, detail: detail)
        }
        .toggleStyle(
            SettingsCenteredSwitch(
                tint: Color(nsColor: DesignTokens.Settings.switchTint(dark: surface.dark))
            )
        )
        .settingsRowChrome(twoLine: detail != nil)
    }
}

/// A system switch for a setting that lives outside the plain flags, such as
/// a notification channel or the login item. The label and switch metrics are
/// the same as `SettingsToggle`.
struct SettingsToggleRow: View {
    @Binding var isOn: Bool
    let title: String
    var detail: String?
    @Environment(\.settingsSurface) private var surface

    var body: some View {
        Toggle(isOn: $isOn) {
            SettingsRowLabel(title, detail: detail)
        }
        .toggleStyle(
            SettingsCenteredSwitch(
                tint: Color(nsColor: DesignTokens.Settings.switchTint(dark: surface.dark))
            )
        )
        .settingsRowChrome(twoLine: detail != nil)
    }
}

/// A one-line label with a trailing system control, the native settings row.
/// The control is centred on the row, so a two-line label never lifts it onto
/// the title's first line.
struct SettingsControlRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: DesignTokens.Space.m) {
            SettingsRowLabel(title, detail: detail)
            Spacer(minLength: DesignTokens.Space.m)
            control
        }
        .settingsRowChrome(twoLine: detail != nil)
    }
}

/// A path or URL row: the title, the value beneath it in the caption size,
/// middle truncation and the kit's copy capsule centred on the row. Server and
/// Developer show the same two paths with the same row.
struct SettingsPathRow: View {
    let title: String
    let path: String
    let copyLabel: String
    /// A row aligns every trailing control to the row edge; other pages keep
    /// their measured centred copy capsule.
    var alignsCopyTrailing = false

    var body: some View {
        HStack(spacing: DesignTokens.Space.l) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.xxs) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(verbatim: path)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SettingsCopyButton(
                value: path,
                label: copyLabel,
                alignsTrailing: alignsCopyTrailing
            )
        }
        .settingsRowChrome(twoLine: true)
    }
}

/// The pane's own filter field: a native search field with its rounded bezel,
/// its own magnifier and a centred placeholder. Shortcuts uses it so its
/// filter reads as a search field, not a text box.
struct SettingsFilterField: View {
    let title: String
    @Binding var text: String

    var body: some View {
        GeometryReader { proxy in
            SettingsSearchField(
                text: $text,
                focusRequests: 0,
                onSubmit: {},
                placeholder: title,
                showsFilterChrome: true
            )
            // The footer leaves a row-text gutter on the trailing side, so
            // the field adds it back to land on the card's outer edge.
            .frame(
                width: proxy.size.width + DesignTokens.Settings.cardRowInset,
                alignment: .leading
            )
        }
        .frame(height: DesignTokens.Settings.searchFieldHeight)
    }
}

/// An empty state: a 28 pt symbol, a title, one caption and at most one
/// capsule button.
struct SettingsEmptyState: View {
    let symbol: String
    let title: String
    let caption: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: DesignTokens.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: DesignTokens.Icon.emptyState))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Space.xxxl)
    }
}

/// Filters the visible controls with the sidebar search field. When the query
/// matches at least one control in the pane, only matching rows stay; a query
/// that matches only the pane title leaves the pane intact.
struct SettingsSearchFilter {
    let query: String
    let pane: SettingsPane

    init(query: String, pane: SettingsPane) {
        self.query = query
        self.pane = pane
    }

    private var needle: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    var isActive: Bool { !needle.isEmpty }

    /// True when the query names a control in this pane, so rows can filter.
    var filtersControls: Bool {
        guard isActive else { return false }
        return pane.controls.contains { $0.matches(needle) }
    }

    func shows(_ control: SettingsControl) -> Bool {
        guard filtersControls else { return true }
        return control.matches(needle)
    }

    /// A row that has no single config control, such as the update check.
    func showsRow(_ keywords: [String]) -> Bool {
        guard filtersControls else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

extension SettingsControl {
    /// The search field matches the row's label and its synonyms.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return ([rawValue] + keywords).contains {
            $0.localizedCaseInsensitiveContains(needle)
        }
    }
}

/// A quiet line for a pane whose controls were all filtered out.
struct SettingsNoMatches: View {
    let query: String

    var body: some View {
        Text("No settings match \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}.")
            .foregroundStyle(.secondary)
    }
}
