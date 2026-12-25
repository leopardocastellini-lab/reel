import ReelCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preference.appearance) private var appearance = Appearance.dark
    @AppStorage(Preference.language) private var language = "en-US"
    @AppStorage(Preference.simultaneous) private var simultaneous = 2
    @AppStorage(Preference.wifiOnly) private var wifiOnly = true
    @AppStorage(Preference.notify) private var notify = true
    @AppStorage(Preference.autoplay) private var autoplay = true
    @AppStorage(Preference.skip) private var skip = 10
    @AppStorage(Preference.engine) private var engine = EnginePreference.automatic
    @State private var refreshing = false

    var body: some View {
        List {
            Section("Accounts") {
                NavigationLink { RealDebridSettings() } label: { LabeledContent("Real-Debrid") { AccountLabel(status: model.account) } }.accessibilityIdentifier("realDebrid")
                NavigationLink { TMDBSettings() } label: { LabeledContent("TMDB", value: model.hasTMDBKey ? String(localized: "Connected") : String(localized: "Optional")) }
            }
            Section("Downloads") {
                Stepper(value: $simultaneous, in: 1...5) { LabeledContent("At the same time", value: "\(simultaneous)") }
                Toggle("Only on Wi-Fi", isOn: $wifiOnly)
                Toggle("Notify when finished", isOn: $notify)
                NavigationLink { StorageView() } label: { Text("Storage") }
            }
            Section("Playback") {
                Toggle("Play next episode automatically", isOn: $autoplay)
                Picker("Skip by", selection: $skip) { ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) } }
                Picker("Player", selection: $engine) { ForEach(EnginePreference.allCases) { Text($0.label).tag($0) } }
            }
            Section {
                Picker("Titles and descriptions", selection: $language) { Text(verbatim: "Italiano").tag("it-IT"); Text(verbatim: "English").tag("en-US") }
                Button { refreshing = true; Task { await model.refreshMetadata(model.snapshot.items.map(\.id)); refreshing = false } } label: { HStack { Text("Update All Details"); Spacer(); if refreshing { ProgressView() } } }.disabled(refreshing || model.snapshot.items.isEmpty)
            } header: { Text("Details") } footer: { Text("Italian needs a TMDB key. Without one, details are in English.") }
            Section("Appearance") { Picker("Theme", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented) }
            Section {
                NavigationLink("Adding from Stremio") { ScrollView { HowToAdd().padding(28) }.navigationTitle("Adding from Stremio") }
                NavigationLink("Diagnostics") { DiagnosticsView() }
                NavigationLink("About") { AboutView() }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.background)
        .navigationTitle("Settings")
        .onChange(of: simultaneous) { model.applyDownloadSettings() }
        .onChange(of: wifiOnly) { model.applyDownloadSettings() }
        .task { await model.refreshAccount() }
    }
}

struct AccountLabel: View {
    let status: AccountStatus
    var body: some View {
        switch status {
        case .notConnected: Text("Not connected")
        case .checking: ProgressView()
        case .connected(let account): Text(account.isPremium ? "Connected" : "Subscription inactive").foregroundStyle(account.isPremium ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
        case .invalid: Text("Token rejected").foregroundStyle(.orange)
        case .unreachable: Text("Cannot be reached")
        }
    }
}

struct RealDebridSettings: View {
    @Environment(AppModel.self) private var model
    @State private var replacing = false
    @State private var disconnecting = false

    var body: some View {
        List {
            switch model.account {
            case .connected(let account) where !replacing:
                Section {
                    LabeledContent("Account", value: account.username)
                    LabeledContent("Subscription") { AccountLabel(status: model.account) }
                    if let date = account.expirationDate { LabeledContent("Valid until", value: date.formatted(date: .long, time: .omitted)) }
                }
                Section { Button("Replace Token") { replacing = true }; Button("Remove Token", role: .destructive) { disconnecting = true } }
            case .unreachable where !replacing:
                Section { Text("Real-Debrid cannot be reached right now. Your token is still saved, and downloaded films keep working."); Button("Try Again") { Task { await model.refreshAccount() } }; Button("Replace Token") { replacing = true }; Button("Remove Token", role: .destructive) { disconnecting = true } }
            default:
                Section { TokenEntry { replacing = false } } footer: { Text("Find your token at real-debrid.com/apitoken. It is kept in the Keychain on this device and only ever sent to Real-Debrid.") }
                if model.account == .invalid { Section { Button("Remove Token", role: .destructive) { disconnecting = true } } }
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.background)
        .navigationTitle("Real-Debrid")
        .confirmationDialog("Remove your token?", isPresented: $disconnecting, titleVisibility: .visible) { Button("Remove Token", role: .destructive) { model.disconnect(); replacing = false } } message: { Text("Downloaded films stay. New downloads from Real-Debrid need a token again.") }
    }
}

struct TokenEntry: View {
    @Environment(AppModel.self) private var model
    var done: () -> Void
    @State private var token = ""
    @State private var checking = false
    @State private var problem: LocalizedStringKey?

    var body: some View {
        SecureField("API token", text: $token).textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(check).accessibilityIdentifier("token")
        if let problem { Label(problem, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange) }
        Button(action: check) { HStack { Text("Connect"); Spacer(); if checking { ProgressView() } } }.disabled(token.isEmpty || checking).accessibilityIdentifier("connect")
    }

    private func check() {
        guard !token.isEmpty, !checking else { return }
        checking = true; problem = nil
        Task {
            switch await model.connect(token: token) {
            case .connected: token = ""; done()
            case .invalid: problem = "Real-Debrid did not accept this token."
            default: problem = "Real-Debrid cannot be reached. Check your connection."
            }
            checking = false
        }
    }
}

struct TMDBSettings: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var checking = false
    @State private var failed = false

    var body: some View {
        List {
            Section {
                if model.hasTMDBKey { LabeledContent("Status", value: String(localized: "Connected")); Button("Remove Key", role: .destructive) { Task { _ = await model.setTMDBKey("") } } } else {
                    SecureField("API Read Access Token", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if failed { Label("TMDB did not accept this key.", systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.orange) }
                    Button { checking = true; failed = false; Task { failed = !(await model.setTMDBKey(key)); if !failed { key = "" }; checking = false } } label: { HStack { Text("Connect"); Spacer(); if checking { ProgressView() } } }.disabled(key.isEmpty || checking)
                }
            } footer: { Text("A free TMDB key adds Italian descriptions, better matches and episode pictures. Create one at themoviedb.org under Settings, API. Reel works without it.") }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.background)
        .navigationTitle("TMDB")
    }
}

struct DiagnosticsView: View {
    @State private var text = ""
    var body: some View {
        ScrollView { Text(verbatim: text.isEmpty ? "—" : text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
            .navigationTitle("Diagnostics")
            .safeAreaInset(edge: .bottom) { Text("Links and tokens are removed before anything is written here.").font(.footnote).foregroundStyle(.secondary).padding(12) }
            .toolbar { ShareLink(item: text).disabled(text.isEmpty) }
            .onAppear { text = EventLog.shared.text }
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section { LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") }
            Section("Film and series information") {
                Text(verbatim: "This product uses the TMDB API but is not endorsed or certified by TMDB.")
                Link("themoviedb.org", destination: URL(string: "https://www.themoviedb.org")!)
                Text("Without a TMDB key, information comes from Cinemeta, Stremio's public catalogue.")
            }
            Section("Player") {
                Text("Reel plays films with VLCKit by VideoLAN, under the LGPL 2.1 license, and with Apple's AVFoundation.")
                Link("code.videolan.org/videolan/VLCKit", destination: URL(string: "https://code.videolan.org/videolan/VLCKit")!)
            }
            Section("Privacy") { Text("Reel has no analytics and no server of its own. Only titles and years are sent to look up information, never your links.") }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.background)
        .navigationTitle("About")
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    let finish: () -> Void
    @State private var step = 0

    var body: some View {
        VStack(spacing: 0) {
            Group { if step == 0 { connect } else { ScrollView { HowToAdd().padding(.horizontal, 32).padding(.top, 44) } } }.frame(maxHeight: .infinity)
            VStack(spacing: 10) {
                if step == 0 { Button(isConnected ? "Continue" : "Skip for Now") { withAnimation { step = 1 } }.buttonStyle(QuietButton(wide: true)) } else { Button("Start", action: finish).buttonStyle(PrimaryButton(wide: true)).accessibilityIdentifier("start") }
            }
            .frame(maxWidth: 420).padding(28)
        }
        .background(Theme.background)
        .interactiveDismissDisabled()
    }

    private var isConnected: Bool { if case .connected = model.account { true } else { false } }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Films that travel with you").font(.system(size: 38, weight: .bold, design: .serif))
            Text("Reel keeps the films and series you choose on this device, so they play without internet.").foregroundStyle(.secondary)
            Form {
                if case .connected(let account) = model.account { Label("Connected as \(account.username)", systemImage: "checkmark.circle") } else {
                    Section { TokenEntry {} } header: { Text("Real-Debrid") } footer: { Text("Find your token at real-debrid.com/apitoken. It is kept in the Keychain on this device and only ever sent to Real-Debrid.") }
                }
            }
            .scrollContentBackground(.hidden).padding(.horizontal, -20)
        }
        .padding(.horizontal, 32).padding(.top, 44)
    }
}

struct HowToAdd: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Adding from Stremio").font(.system(size: 34, weight: .bold, design: .serif))
            way("Share", "square.and.arrow.up", "Wherever Stremio shows its share button for a stream, choose Add to Reel. If you do not see it, tap More in the share sheet and switch it on.")
            way("Copy the link", "link", "Hold a stream, choose Copy Stream Link, then tap + in Reel and paste. A shortcut can do this in one tap; the installation guide shows how.")
            way("One tap", "hand.tap", "In Stremio's settings, set the external player to VidHub. Tapping a stream then opens it in Reel. Do this only if you do not use VidHub.")
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    private func way(_ title: LocalizedStringKey, _ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 4) { Text(title).font(.headline); Text(text).foregroundStyle(.secondary) }
        }
    }
}
