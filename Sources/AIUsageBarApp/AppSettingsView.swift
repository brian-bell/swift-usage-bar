import SwiftUI
import UsageCore

/// Standalone Settings window content, presented via the `Settings` scene (⌘,).
/// Controls are split across toolbar-style tabs (General / Providers / Notifications), but all
/// edits are staged in one draft shared by the tabs and only committed on OK; Cancel discards.
struct AppSettingsView: View {
    @Bindable var model: UsageBarShellModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft = AppSettingsDraft.placeholder
    @ViewState private var selectedTab = SettingsTab.initial
    @ViewState private var cloudflareSettingsError: CloudflareSettingsError?
    // Which provider disclosures are open. Held here so it survives closing and
    // reopening the Settings window; stale providers are folded in on open by
    // `expandedProviders(remembering:)`, which is where that decision is tested.
    @ViewState private var expandedProviders: Set<ProviderID> = []

    // Tab panes use plain stacks rather than a grouped Form (Form would scroll every
    // tab). The window hugs content up to maxHeight; Providers is its own ScrollView
    // so later cards — xAI team ID and management key — stay reachable.
    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                GeneralSettingsPane(
                    draft: $draft,
                    launchAtLoginError: model.launchAtLoginError
                )
                .settingsTabItem(.general)

                ProvidersSettingsPane(
                    draft: $draft,
                    expandedProviders: $expandedProviders,
                    statusRows: model
                        .providerStatusViewModel(stagedVisibility: draft.providerVisibility)
                        .rows,
                    cursorDashboardOnly: model.cursorDashboardOnly
                )
                .settingsTabItem(.providers)

                NotificationsSettingsPane(draft: $draft)
                    .settingsTabItem(.notifications)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if let cloudflareSettingsError {
                Text(cloudflareSettingsError.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .accessibilityIdentifier(AccessibilityID.settingsCancel)
                .keyboardShortcut(.cancelAction)

                Button("OK") {
                    do throws(CloudflareSettingsError) {
                        try draft.saveCloudflareSettings(to: model)
                        cloudflareSettingsError = nil
                    } catch {
                        cloudflareSettingsError = error
                        selectedTab = .providers
                        if draft.visibility(for: .cloudflare) { expandedProviders.insert(.cloudflare) }
                        return
                    }
                    let attemptedLaunchChange = draft.apply(to: model)
                    if attemptedLaunchChange, model.launchAtLoginError != nil {
                        // Keep the dialog open so the failure/approval message stays visible,
                        // and re-sync the toggle to launch-at-login's effective state.
                        draft = .capture(from: model)
                        selectedTab = .general
                    } else {
                        dismiss()
                    }
                }
                .accessibilityIdentifier(AccessibilityID.settingsOK)
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        // Wider than the mockup's 460: at that width Codex's real status line
        // ("Live · ChatGPT API (local Codex credential) · updated 2 min ago") wraps once
        // the leading chevron, icon, and trailing switch take their share.
        // maxHeight keeps the window on a 13" content area; without it, eight
        // provider cards plus an expanded xAI chain grow off the display.
        .frame(width: 500)
        .frame(maxHeight: 640)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            draft = .capture(from: model)
            cloudflareSettingsError = nil
            selectedTab = SettingsTab.initial
            expandedProviders = model.providerStatusViewModel
                .expandedProviders(remembering: expandedProviders)
        }
        .onDisappear { draft = .capture(from: model) }
    }
}

// MARK: - Tab panes

private struct GeneralSettingsPane: View {
    @Binding var draft: AppSettingsDraft
    let launchAtLoginError: String?

    var body: some View {
        SettingsPaneLayout {
            SettingsGroup {
                SettingsRow("Refresh every") {
                    Picker("Refresh every", selection: $draft.pollInterval) {
                        Text("1 minute").tag(TimeInterval(60))
                        Text("2 minutes").tag(TimeInterval(120))
                        Text("5 minutes").tag(TimeInterval(300))
                        Text("10 minutes").tag(TimeInterval(600))
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier(AccessibilityID.settingsPollInterval)
                }

                SettingsCaption("Also refreshes on wake and with Refresh Now.")
            }

            SettingsGroup {
                SettingsRow("Launch at login") {
                    Toggle("Launch at login", isOn: $draft.launchAtLoginEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityIdentifier(AccessibilityID.settingsLaunchAtLogin)
                }

                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(AccessibilityID.settingsLaunchAtLoginError)
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.settingsTabGeneral)
    }
}

/// Internal (not fileprivate) so the hosted UI suite can host the pane
/// standalone — AX can't switch TabView tabs in-process, per the suite doc.
struct ProvidersSettingsPane: View {
    @Binding var draft: AppSettingsDraft
    @Binding var expandedProviders: Set<ProviderID>
    let statusRows: [ProviderStatusRow]
    var cursorDashboardOnly = false

    var body: some View {
        ScrollView {
            SettingsPaneLayout {
                // One card per provider inside a single group, separated by hairlines,
                // as in the round-2 mockup.
                SettingsGroup(spacing: 0) {
                    ForEach(Array(statusRows.enumerated()), id: \.element.id) { index, status in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 2)
                        }

                        ProviderSettingsRow(
                            status: status,
                            dashboardOnly: cursorDashboardOnly && status.provider == .cursor,
                            isVisible: Binding(
                                get: { draft.visibility(for: status.provider) },
                                set: { draft.providerVisibility[status.provider] = $0 }
                            ),
                            isExpanded: Binding(
                                get: { expandedProviders.contains(status.provider) },
                                set: { isExpanded in
                                    if isExpanded {
                                        expandedProviders.insert(status.provider)
                                    } else {
                                        expandedProviders.remove(status.provider)
                                    }
                                }
                            ),
                            workspace: $draft.openCodeGoWorkspace,
                            xaiTeamID: $draft.xaiTeamID,
                            xaiManagementKey: $draft.xaiManagementKey,
                            cloudflareAccountID: $draft.cloudflareAccountID,
                            cloudflareToken: $draft.cloudflareToken
                        )
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .accessibilityIdentifier(AccessibilityID.settingsTabProviders)
    }
}

/// A provider's toggle plus its expandable retrieval chain. Turning the provider
/// off drops the disclosure entirely — a hidden provider reads no sources, so it
/// has no chain to tell.
private struct ProviderSettingsRow: View {
    let status: ProviderStatusRow
    let dashboardOnly: Bool
    @Binding var isVisible: Bool
    @Binding var isExpanded: Bool
    @Binding var workspace: String
    @Binding var xaiTeamID: String
    @Binding var xaiManagementKey: String
    @Binding var cloudflareAccountID: String
    @Binding var cloudflareToken: String

    /// Width reserved for the chevron, so a provider with no disclosure (hidden)
    /// still lines its name up with the expandable cards above and below it.
    private static let chevronWidth: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if isVisible, !dashboardOnly {
                    ProviderDisclosureChevron(
                        isExpanded: $isExpanded,
                        provider: status.provider,
                        providerName: status.providerName
                    )
                } else {
                    Color.clear.frame(width: Self.chevronWidth, height: 1)
                }

                ProviderIconView(provider: status.provider, size: 14)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(status.providerName)
                        .font(.system(size: 13, weight: .semibold))
                    ProviderStatusLineView(status: status, dashboardOnly: isVisible && dashboardOnly)
                }

                Spacer(minLength: 12)

                Toggle(status.providerName, isOn: $isVisible)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityIdentifier(AccessibilityID.settingsProviderToggle(status.provider))
            }

            if isVisible, !dashboardOnly, isExpanded {
                ProviderChainView(
                    chain: status.chain,
                    workspace: $workspace,
                    xaiTeamID: $xaiTeamID,
                    xaiManagementKey: $xaiManagementKey,
                    cloudflareAccountID: $cloudflareAccountID,
                    cloudflareToken: $cloudflareToken
                )
                    .padding(.leading, Self.chevronWidth + 22)
            }
        }
    }
}

/// The mockup's leading disclosure triangle: a bare chevron that rotates, rather
/// than a `DisclosureGroup`, so the chevron can sit ahead of the provider icon
/// and name instead of owning the whole row.
private struct ProviderDisclosureChevron: View {
    @Binding var isExpanded: Bool
    let provider: ProviderID
    let providerName: String

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                isExpanded.toggle()
            }
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 12, height: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show \(providerName) data sources")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityIdentifier(AccessibilityID.settingsProviderDisclosure(provider))
    }
}

private struct ProviderStatusLineView: View {
    let status: ProviderStatusRow
    let dashboardOnly: Bool

    var body: some View {
        let text = dashboardOnly ? "Dashboard only" : status.text
        let indicator = dashboardOnly ? ProviderStatusIndicator.off : status.indicator
        HStack(spacing: 6) {
            Circle()
                .fill(indicator.dotColor)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(status.providerName) status: \(text)")
        .accessibilityIdentifier(AccessibilityID.settingsProviderStatus(status.provider))
    }
}

/// The contents of a provider's disclosure: numbered chain steps, the caption
/// explaining them, a recovery callout when stale, and provider-specific setup fields.
private struct ProviderChainView: View {
    let chain: ProviderChainSection
    @Binding var workspace: String
    @Binding var xaiTeamID: String
    @Binding var xaiManagementKey: String
    @Binding var cloudflareAccountID: String
    @Binding var cloudflareToken: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The numbered steps sit in their own inset box, as in the mockup, so
            // the chain reads as one unit distinct from the caption below it.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(chain.steps.enumerated()), id: \.element.id) { index, step in
                    if index > 0 {
                        Divider()
                    }

                    ProviderChainStepView(step: step, provider: chain.provider)
                        .padding(.vertical, 5)
                }
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )

            if let caption = chain.caption {
                SettingsCaption(caption)
            }

            if let callout = chain.recoveryCallout {
                RecoveryCalloutView(text: callout, provider: chain.provider)
            }

            if chain.showsWorkspaceField {
                SettingsRow(chain.workspaceFieldLabel) {
                    TextField(chain.workspaceFieldPlaceholder, text: $workspace)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 190)
                        .accessibilityLabel(chain.workspaceFieldAccessibilityLabel)
                        .accessibilityIdentifier(AccessibilityID.settingsProviderWorkspace(chain.provider))
                }

                if let workspaceCaption = chain.workspaceCaption {
                    SettingsCaption(workspaceCaption)
                }
            }

            if chain.showsXAICredentialFields {
                SettingsRow(chain.teamIDFieldLabel) {
                    TextField(chain.teamIDFieldPlaceholder, text: $xaiTeamID)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 190)
                        .accessibilityLabel(chain.teamIDFieldAccessibilityLabel)
                        .accessibilityIdentifier(AccessibilityID.settingsProviderTeamID(chain.provider))
                }

                SettingsRow(chain.managementKeyFieldLabel) {
                    SecureField(chain.managementKeyFieldPlaceholder, text: $xaiManagementKey)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 190)
                        .accessibilityLabel(chain.managementKeyFieldAccessibilityLabel)
                        .accessibilityIdentifier(AccessibilityID.settingsProviderManagementKey(chain.provider))
                }

                if let caption = chain.xaiCredentialCaption {
                    SettingsCaption(caption)
                }
            }

            if chain.provider == .cloudflare {
                SettingsRow("Account ID") {
                    TextField("32 hexadecimal characters", text: $cloudflareAccountID)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 190)
                        .accessibilityLabel("Cloudflare account ID")
                }

                SettingsRow("API token") {
                    SecureField("Paste or replace token", text: $cloudflareToken)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 190)
                        .accessibilityLabel("Cloudflare API token")
                }
            }
        }
    }
}

private struct ProviderChainStepView: View {
    let step: ProviderChainStepRow
    let provider: ProviderID

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(step.number).")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .trailing)

            Circle()
                .fill(step.indicator?.dotColor ?? .clear)
                .frame(width: 6, height: 6)

            Text(step.name)
                .font(.caption)
                .fontWeight(step.isEmphasized ? .semibold : .regular)
                .foregroundStyle(step.textStyle)

            Spacer(minLength: 12)

            Text(step.stateText)
                .font(.caption)
                .fontWeight(step.isEmphasized ? .semibold : .regular)
                .foregroundStyle(step.textStyle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(step.number), \(step.name): \(step.stateText)")
        .accessibilityIdentifier(AccessibilityID.settingsProviderChain(provider, step: step.number))
    }
}

/// Amber-tinted guidance box shown inside a stale provider's disclosure.
private struct RecoveryCalloutView: View {
    let text: String
    let provider: ProviderID

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(Color.orange)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier(AccessibilityID.settingsProviderCallout(provider))
    }
}

private struct SettingsCaption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension ProviderChainStepRow {
    /// Ink for a step's text: amber for a failure, muted for standing by,
    /// primary for the step that produced the data.
    var textStyle: Color {
        switch style {
        case .failed:
            return .orange
        case .standingBy:
            return .secondary
        case .used:
            return .primary
        }
    }
}

private extension ProviderStatusIndicator {
    var dotColor: Color {
        switch self {
        case .live:
            return .green
        case .stale:
            return .orange
        case .off, .checking:
            return .secondary
        }
    }
}

/// Internal (not fileprivate) so the hosted UI suite can host the pane
/// standalone — AX can't switch TabView tabs in-process, per the suite doc.
struct NotificationsSettingsPane: View {
    @Binding var draft: AppSettingsDraft

    var body: some View {
        SettingsPaneLayout {
            SettingsGroup {
                ForEach(Array(draft.warningThresholds.enumerated()), id: \.offset) { index, threshold in
                    SettingsRow("Alert below") {
                        HStack(spacing: 6) {
                            Text("\(threshold)")
                                .monospacedDigit()
                            Stepper(
                                "Alert below",
                                value: thresholdBinding(at: index),
                                in: WarningThresholds.validRange,
                                step: 1
                            )
                            .labelsHidden()
                            .accessibilityIdentifier(AccessibilityID.settingsWarningThreshold(index))
                            Text("% remaining")

                            Button {
                                draft.removeWarning(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove warning")
                            .accessibilityIdentifier(AccessibilityID.settingsWarningRemove(index))
                        }
                    }
                }

                Button("Add warning") {
                    draft.addWarning()
                }
                .disabled(!draft.canAddWarning)
                .accessibilityIdentifier(AccessibilityID.settingsWarningAdd)

                SettingsCaption(
                    "One alert per level, per usage window, each reset cycle. "
                        + "Stale data never alerts. Remove every level to turn alerts off."
                )
            }
        }
        .accessibilityIdentifier(AccessibilityID.settingsTabNotifications)
    }

    /// Index bindings outlive their row for one render pass when a row is
    /// removed; guard so that pass reads nothing. Writes go through the
    /// draft's `updateWarning` intent, which keeps rows off each other's
    /// levels and ignores stale indices itself.
    private func thresholdBinding(at index: Int) -> Binding<Int> {
        Binding(
            get: {
                draft.warningThresholds.indices.contains(index)
                    ? draft.warningThresholds[index]
                    : WarningThresholds.defaultValue[0]
            },
            set: { newValue in
                draft.updateWarning(at: index, to: newValue)
            }
        )
    }
}

// MARK: - Shared pane chrome

/// Common spacing/alignment for every tab's groups, so panes differ only in their controls.
private struct SettingsPaneLayout<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

/// The mockup's rounded, hairline-bordered container. Hand-rolled rather than
/// `GroupBox` so the Providers tab can host edge-to-edge dividers between cards,
/// and rather than a grouped `Form`, which would add a second scroll view.
private struct SettingsGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
    }
}

/// A settings row: label pinned left, control pinned right. `LabeledContent`
/// only spreads like this inside a `Form`, which would bring a scroll view.
private struct SettingsRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    init(_ label: String, @ViewBuilder control: () -> Control) {
        self.label = label
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
            Spacer(minLength: 12)
            control
        }
        .frame(minHeight: 22)
    }
}

private extension View {
    func settingsTabItem(_ tab: SettingsTab) -> some View {
        tabItem {
            Label(tab.title, systemImage: tab.systemImage)
        }
        .tag(tab)
    }
}
