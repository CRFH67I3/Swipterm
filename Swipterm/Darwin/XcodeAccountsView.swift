#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI
    import SwiptermDarwin

    struct XcodeAccountsView: View {
        let store: XcodeStore
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?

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
                                let label = Text(verbatim: account)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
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
                                    Button("Sign Out", role: .destructive) { signingOut = account }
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
                .confirmationDialog(
                    "Sign Out of \(signingOut ?? "")?",
                    isPresented: Binding { signingOut != nil } set: { if !$0 { signingOut = nil } },
                    titleVisibility: .visible,
                    presenting: signingOut
                ) { account in
                    Button("Sign Out", role: .destructive) { signOut(account) }
                }
                .refreshable { await load() }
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

        private func signOut(_ account: String) {
            isSigningOut = true
            Task {
                defer { isSigningOut = false }
                do {
                    let removed = try await store.signOut(account)
                    accounts?.removeAll { $0 == removed }
                } catch {
                    alert = AlertState(String(localized: "Couldn’t Sign Out"), errorMessage: error.diagnosticMessage)
                }
            }
        }
    }

    struct XcodeAccountView: View {
        let store: XcodeStore
        let account: String
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?

        @Environment(\.dismiss) private var dismiss
        @State private var details: XcodeAccountDetails?
        @State private var isLoading = false

        var body: some View {
            Form {
                if let teams = details?.teams, !teams.isEmpty {
                    Section("Teams") {
                        ForEach(teams) { team in
                            NavigationLinkCompat(value: XcodeRoute.team(account, team), path: $path) {
                                XcodeLabel(
                                    title: team.name,
                                    detail: team.kind == .personal ? String(localized: "Personal Team") : String(localized: "Developer Team")
                                )
                            }
                        }
                    }
                }
            }
            .overlay {
                if details == nil, isLoading {
                    ProgressView()
                } else if details?.teams.isEmpty == true {
                    ContentUnavailableViewCompat(title: "No Teams", systemImage: "person.3")
                }
            }
            .navigationTitle(title)
            .refreshable { await load() }
            .task { if details == nil { await load() } }
        }

        private var title: Text {
            if let name = details?.member, !name.isEmpty {
                return Text(verbatim: name)
            }
            return Text("Apple Account")
        }

        private func load() async {
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                details = try await store.portal(for: account).accountDetails()
            } catch {
                guard !Task.isCancelled else { return }
                alert = .xcodeLoadFailure(
                    String(localized: "Couldn’t Load Teams"), error: error, retry: load,
                    dismiss: details == nil ? dismiss : nil
                )
            }
        }
    }

    struct XcodeTeamView: View {
        let store: XcodeStore
        let account: String
        let team: XcodeTeam
        @Binding var path: [XcodeRoute]
        @Binding var alert: AlertState?

        @State private var isDownloading = false

        var body: some View {
            Form {
                if team.kind != .personal, !team.role.isEmpty {
                    Section {
                        LabeledContentCompat("Role", value: team.role)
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
            }
            .navigationTitle(Text(verbatim: team.name))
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
