import SwiftUI

struct SettingsView: View {
    @Environment(JournalStore.self) private var store
    let sync: JournalSync
    @State private var name = ""
    @State private var renaming = false
    @State private var error: String?

    var body: some View {
        List {
            Section("Profile") {
                Button {
                    name = store.me.name
                    renaming = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Display name")
                        Text(store.me.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Edit display name")
                .accessibilityValue(store.me.name)
                .accessibilityIdentifier("settings-display-name")
            }

            Section("Sync") {
                SyncSettingsLink(sync: sync)
            }

            Section("Sharing") {
                NavigationLink {
                    SharingConnectionsView()
                } label: {
                    Label("Sharing connections", systemImage: "link")
                }
                .accessibilityIdentifier("sharing-connections")
            }

            Section {
                if let consent = store.analytics.consent {
                    @Bindable var editableConsent = consent
                    Toggle("Share usage analytics", isOn: $editableConsent.sharingPreference)
                        .toggleStyle(SettingsRowSwitchStyle())
                        .accessibilityIdentifier("share-usage-analytics")
                        .accessibilityHint("Shares app usage and diagnostics to help improve Ledger.")
                }
                PrivacyPolicyLink(fillsRow: true)
            } header: {
                Text("Privacy")
            } footer: {
                if store.analytics.consent != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Sharing usage and diagnostics is optional. We include whether iCloud Sync is on and whether you’ve ever changed your display name on this device. We exclude journal contents.")
                        Text("A random ID links analytics, errors and logs from this installation, not your name or account.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink.opacity(0.8))
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .alert("Your name", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: saveName)
        }
        .alert("Couldn’t save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func saveName() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            try store.renameMe(clean)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Keep the native switch appearance but give the settings row one explicit
/// action. The decorative switch cannot intercept or duplicate a row tap.
private struct SettingsRowSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack {
                configuration.label
                Spacer()
                Toggle(isOn: configuration.$isOn) { EmptyView() }
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

struct PrivacyPolicyLink: View {
    static let destination = URL(string: "https://tabletop-ledger.github.io/tabletop-ledger/privacy/")!
    var fillsRow = false

    var body: some View {
        Link(destination: Self.destination) {
            HStack(spacing: 8) {
                Text("Privacy Policy").underline(!fillsRow)
                if fillsRow { Spacer() }
                Image(systemName: "arrow.up.right")
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .frame(minHeight: fillsRow ? nil : 44)
            .contentShape(Rectangle())
        }
        .accessibilityHint("Opens in your browser.")
    }
}

#if DEBUG
private final class PreviewAnalyticsSink: AnalyticsSink {
    func capture(_ event: ProductEvent) {}
    func captureWriteFailure(_ operation: JournalWriteOperation) {}
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {}
    func captureCatalogFailure(_ failure: CatalogFailure) {}
    func stopAndDiscard() {}
}

#Preview("Settings") {
    let id = "settings-preview-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: id)!
    let consent = AnalyticsConsent(defaults: defaults) { PreviewAnalyticsSink() }
    let store = JournalStore(url: URL.temporaryDirectory.appending(path: "\(id).json"),
                             analytics: ProductAnalytics(consent: consent))
    try? store.renameMe("Casey Fern")
    let sync = JournalSync(store: store, cloud: CloudKitJournal(containerID: nil))

    return NavigationStack {
        SettingsView(sync: sync)
    }
    .environment(store)
    .tint(Theme.forest)
    .preferredColorScheme(.light)
}
#endif
