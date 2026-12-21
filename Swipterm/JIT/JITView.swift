#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI
    import UIKit

    struct JITRow: View {
        @Environment(SwiptJIT.self) private var jit

        @State private var isPresented = false

        var body: some View {
            WithPerceptionTracking {
                if !jit.hidesSettings {
                    Button {
                        isPresented = true
                    } label: {
                        LabeledContentCompat {
                            Text(jit.isActive ? "Enabled" : "Not Enabled")
                        } label: {
                            Text(verbatim: "JIT")
                        }
                    }
                    .foregroundStyle(.primary)
                    .sheet(isPresented: $isPresented) {
                        NavigationStackCompat {
                            JITView()
                        }
                    }
                }
            }
        }
    }

    private struct JITView: View {
        @Environment(SwiptJIT.self) private var jit

        var body: some View {
            WithPerceptionTracking {
                let isEnabled = jit.isActive || jit.status == .enabling
                let errorMessage = jit.errorMessage
                Form {
                    Section {
                        Toggle("Enabled", isOn: Binding {
                            isEnabled
                        } set: { enabled in
                            jit.setEnabled(enabled)
                        })
                        .disabled(!jit.isConnected && !jit.isPrepared)

                        LabeledContentCompat("Swipt Status") {
                            Text(statusText)
                        }

                        if jit.requiresToken {
                            EditableValueRow(title: String(localized: "Swipt Token"), value: jit.token, isSecret: true) { token in
                                jit.updateToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
                            }
                        }
                    }
                    .alert("Couldn’t Enable JIT", isPresented: Binding {
                        errorMessage != nil
                    } set: { presented in
                        if !presented {
                            jit.dismissError()
                        }
                    }, presenting: errorMessage) { _ in } message: { message in
                        Text(message)
                    }
                }
                .navigationTitle(Text(verbatim: "JIT"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }

        private var statusText: LocalizedStringKey {
            switch jit.status {
            case .searching: "Searching…"
            case .notFound: "Not Found"
            case .connecting: "Connecting…"
            case .unauthenticated: jit.token.isEmpty ? "Token Required" : "Incorrect Token"
            case .connected: "Connected"
            case .enabling: "Enabling…"
            case .unreachable: "Not Connected"
            }
        }
    }
#endif
