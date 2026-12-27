#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI
    import SwiptermDarwin

    private extension XcodeTeam {
        var displayName: String {
            kind == .personal ? String(localized: "Personal Team") : name
        }

        var displayRole: String? {
            kind == .personal || role.isEmpty ? nil : role
        }
    }

    struct XcodeAccountsView: View {
        let store: XcodeStore
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?
        @Binding var signedOutAccount: String?

        @Environment(\.dismiss) private var dismiss
        @State private var accounts: [String]?
        @State private var isLoading = false
        @State private var isSigningOut = false
        @State private var isSigningIn = false
        @State private var signingOut: String?

        var body: some View {
            WithPerceptionTracking {
                let hasXcode = store.installed?.isEmpty == false
                Form {
                    if let accounts {
                        if accounts.isEmpty {
                            Button("Sign In") { isSigningIn = true }
                        } else {
                            ForEach(accounts, id: \.self) { account in
                                let label = WithPerceptionTracking {
                                    XcodeLabel(title: store.accountName(for: account), detail: account)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Group {
                                    if hasXcode {
                                        NavigationLinkCompat(value: XcodeRoute.account(account), path: $path) {
                                            label
                                        }
                                    } else {
                                        label
                                    }
                                }
                                .swipeActions(allowsFullSwipe: false) {
                                    Button("Sign Out") { signingOut = account }
                                        .tint(.red)
                                        .disabled(isLoading)
                                }
                            }
                        }
                    }
                }
                .disabled(isSigningOut)
                .overlay {
                    if accounts == nil, isLoading { ProgressView() }
                }
                .navigationTitle("Accounts")
                .toolbarItemCompat(isPresent: accounts?.isEmpty == false, placement: .navigationBarTrailing) {
                    Button {
                        isSigningIn = true
                    } label: {
                        Label("Add Account", systemImage: "plus")
                    }
                    .disabled(isLoading || isSigningOut)
                }
                .sheet(isPresented: $isSigningIn) {
                    AppleDeveloperSignInView(
                        anisetteServer: {
                            let mac = try await store.virtualMac()
                            return mac.usesAnisetteServer ? mac.server : nil
                        },
                        signIn: { prompt, server in
                            try await store.signIn(using: prompt, anisetteServer: server)
                        },
                        onSuccess: {
                            Task { await load() }
                        }
                    )
                }
                .modifier(SignOutConfirmation(
                    store: store, account: $signingOut, isSigningOut: $isSigningOut, alert: $alert
                ) { removed in
                    signedOutAccount = removed
                })
                .onChangeCompat(of: signedOutAccount, initial: true) { removed in
                    guard let removed else { return }
                    accounts?.removeAll { $0 == removed }
                    signedOutAccount = nil
                }
                .refreshable { if !isSigningOut { await load() } }
                .task { if accounts == nil { await load() } }
            }
        }

        private func load() async {
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                accounts = try await store.accounts()
            } catch {
                guard !Task.isCancelled else { return }
                alert = .xcodeLoadFailure(
                    String(localized: "Couldn’t Load Accounts"), error: error, retry: load,
                    dismiss: accounts == nil ? dismiss : nil
                )
            }
        }
    }

    struct XcodeAccountView: View {
        let store: XcodeStore
        let account: String
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?
        let didSignOut: (String) -> Void

        @State private var teams: [XcodeTeam]?
        @State private var isLoading = false
        @State private var isSigningOut = false

        var body: some View {
            Form {
                if let teams {
                    if teams.isEmpty {
                        ContentUnavailableViewCompat(title: "No Teams", systemImage: "person.3")
                            .listRowBackground(Color.clear)
                    } else {
                        Section("Teams") {
                            ForEach(teams) { team in
                                NavigationLinkCompat(value: XcodeRoute.team(account, team), path: $path) {
                                    XcodeLabel(title: team.displayName, detail: team.displayRole)
                                }
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                SignOutSection(
                    store: store, account: account, isSigningOut: $isSigningOut, alert: $alert, didSignOut: didSignOut
                )
                .disabled(isLoading)
            }
            .disabled(isSigningOut)
            .modifier(XcodeAccountTitle(store: store, account: account))
            .refreshable { if !isSigningOut { await load() } }
            .task { if teams == nil { await load() } }
        }

        private func load() async {
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                teams = try await store.portal(for: account).teams()
            } catch {
                guard !Task.isCancelled else { return }
                alert = .xcodeLoadFailure(String(localized: "Couldn’t Load Teams"), error: error, retry: load)
            }
        }
    }

    private struct XcodeAccountTitle: ViewModifier {
        let store: XcodeStore
        let account: String

        func body(content: Content) -> some View {
            WithPerceptionTracking {
                let name = Text(verbatim: store.accountName(for: account))
                let email = Text(verbatim: account)
                if #available(iOS 26, *) {
                    content
                        .navigationTitle(name)
                        .navigationSubtitle(email)
                } else {
                    content
                        .navigationTitle(name)
                        .toolbar {
                            ToolbarItem(placement: .principal) {
                                VStack(spacing: 0) {
                                    name.font(.headline)
                                    email.font(.caption).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .truncationMode(.middle)
                            }
                        }
                }
            }
        }
    }

    private struct SignOutSection: View {
        let store: XcodeStore
        let account: String
        @Binding var isSigningOut: Bool
        @Binding var alert: AlertState?
        let didSignOut: (String) -> Void

        @State private var signingOut: String?

        var body: some View {
            Section {
                Button(role: .destructive) {
                    signingOut = account
                } label: {
                    HStack {
                        Text("Sign Out")
                        if isSigningOut {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .modifier(SignOutConfirmation(
                    store: store, account: $signingOut, isSigningOut: $isSigningOut, alert: $alert, didSignOut: didSignOut
                ))
            }
        }
    }

    private struct SignOutConfirmation: ViewModifier {
        let store: XcodeStore
        @Binding var account: String?
        @Binding var isSigningOut: Bool
        @Binding var alert: AlertState?
        let didSignOut: (String) -> Void

        func body(content: Content) -> some View {
            content.confirmationDialog(
                "Sign Out of \(account ?? "")?",
                isPresented: Binding { account != nil } set: { if !$0 { account = nil } },
                titleVisibility: .visible,
                presenting: account
            ) { account in
                Button("Sign Out", role: .destructive) {
                    isSigningOut = true
                    Task {
                        defer { isSigningOut = false }
                        do {
                            let removed = try await store.signOut(account)
                            didSignOut(removed)
                        } catch {
                            alert = AlertState(String(localized: "Couldn’t Sign Out"), errorMessage: error.diagnosticMessage)
                        }
                    }
                }
            }
        }
    }

    struct XcodeTeamView: View {
        let store: XcodeStore
        let account: String
        let team: XcodeTeam
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?
        let didSignOut: (String) -> Void

        @State private var isDownloading = false
        @State private var isSigningOut = false

        var body: some View {
            Form {
                if let role = team.displayRole {
                    Section {
                        LabeledContentCompat("Role", value: role)
                    }
                }
                if team.kind != .appStoreConnect {
                    Section {
                        NavigationLinkCompat(value: XcodeRoute.certificates(account, team), path: $path) {
                            Text("Manage Certificates")
                        }
                        Button(action: downloadProfiles) {
                            HStack {
                                Text("Download Manual Profiles")
                                if isDownloading {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isDownloading)
                    }
                }
                SignOutSection(
                    store: store, account: account, isSigningOut: $isSigningOut, alert: $alert, didSignOut: didSignOut
                )
                .disabled(isDownloading)
            }
            .disabled(isSigningOut)
            .navigationTitle(Text(verbatim: team.displayName))
        }

        private func downloadProfiles() {
            isDownloading = true
            Task {
                defer { isDownloading = false }
                do {
                    try await store.portal(for: account).downloadManualProfiles(for: team)
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Download Provisioning Profiles"), errorMessage: error.diagnosticMessage)
                }
            }
        }
    }
#endif
