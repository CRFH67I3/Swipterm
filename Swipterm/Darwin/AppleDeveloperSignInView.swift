#if DEBUG || SIDELOAD
    import Perception
    import SwiftUI

    @MainActor
    @Perceptible
    final class AppleDeveloperFormPrompt: AppleDeveloperPrompt {
        enum Step {
            case credentials((String, String) -> Void)
            case verificationCode(allowSMS: Bool, incorrect: Bool, (VerificationAction) -> Void)
            case phoneNumber([TrustedPhoneNumber], (TrustedPhoneNumber) -> Void)
            case waiting
        }

        var isPresented = false
        private(set) var step: Step = .waiting

        func credentials() async throws -> (account: String, password: String) {
            try await prompt { reply in
                .credentials { reply(($0, $1)) }
            }
        }

        func verificationCode(allowSMS: Bool, incorrect: Bool) async throws -> VerificationAction {
            try await prompt { .verificationCode(allowSMS: allowSMS, incorrect: incorrect, $0) }
        }

        func choosePhoneNumber(_ phones: [TrustedPhoneNumber]) async throws -> TrustedPhoneNumber {
            try await prompt { .phoneNumber(phones, $0) }
        }

        private func prompt<Value: Sendable>(_ makeStep: (@escaping (Value) -> Void) -> Step) async throws -> Value {
            try Task.checkCancellation()
            let (answers, continuation) = AsyncStream<Value>.makeStream()
            step = makeStep { continuation.yield($0) }
            isPresented = true
            defer {
                continuation.finish()
                step = .waiting
            }
            for await answer in answers {
                return answer
            }
            throw CancellationError()
        }
    }

    struct AppleDeveloperSignInView: View {
        private enum Field {
            case account, password, code
        }

        let signIn: AppleDeveloperFormPrompt
        let cancel: () -> Void

        @State private var account = ""
        @State private var password = ""
        @State private var code = ""
        @State private var showsIncorrectCode = false
        @FocusState private var focusedField: Field?

        private var accountName: String {
            account.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private var canSignIn: Bool {
            !accountName.isEmpty && !password.isEmpty
        }

        var body: some View {
            WithPerceptionTracking {
                let step = signIn.step
                NavigationStackCompat {
                    Form {
                        switch step {
                        case let .credentials(reply):
                            LabeledContentCompat("Apple Account") {
                                TextField("Apple Account", text: $account, prompt: Text("Required"))
                                    .foregroundStyle(.primary)
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .textContentType(.username)
                                    .keyboardType(.emailAddress)
                                    .textInputAutocapitalization(.never)
                                    .disableAutocorrection(true)
                                    .focused($focusedField, equals: .account)
                                    .submitLabel(.next)
                                    .onSubmit { focusedField = .password }
                            }
                            .onAppear { focusedField = .account }
                            LabeledContentCompat("Password") {
                                SecureField("Password", text: $password, prompt: Text("Required"))
                                    .foregroundStyle(.primary)
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .textContentType(.password)
                                    .focused($focusedField, equals: .password)
                                    .submitLabel(.go)
                                    .onSubmit { submitCredentials(reply) }
                            }
                        case let .verificationCode(allowSMS, incorrect, reply):
                            LabeledContentCompat("Verification Code") {
                                TextField("Verification Code", text: $code, prompt: Text("Required"))
                                    .foregroundStyle(.primary)
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .textContentType(.oneTimeCode)
                                    .keyboardType(.numberPad)
                                    .focused($focusedField, equals: .code)
                                    .submitLabel(.go)
                                    .onSubmit { submitVerification(.code(code), to: reply) }
                                    .onChangeCompat(of: code) { code in
                                        self.code = String(code.filter(\.isNumber).prefix(6))
                                    }
                            }
                            .onAppear {
                                if incorrect {
                                    showsIncorrectCode = true
                                } else {
                                    focusedField = .code
                                }
                            }
                            Button("Resend Code") {
                                submitVerification(.resend, to: reply)
                            }
                            if allowSMS {
                                Button("Send Text Message") {
                                    submitVerification(.sms, to: reply)
                                }
                            }
                        case let .phoneNumber(phones, reply):
                            Section("Phone Number") {
                                ForEach(phones, id: \.id) { phone in
                                    Button { reply(phone) } label: {
                                        Text(verbatim: phone.displayNumber)
                                    }
                                }
                            }
                        case .waiting:
                            EmptyView()
                        }
                    }
                    .overlay {
                        if case .waiting = step {
                            ProgressView()
                                .accessibilityLabel("Signing In")
                                .interactiveDismissDisabled()
                        }
                    }
                    .navigationTitle(Text(verbatim: "Apple Developer"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", role: .cancel, action: cancel)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            switch step {
                            case let .credentials(reply):
                                Button("Sign In") { submitCredentials(reply) }
                                    .disabled(!canSignIn)
                            case let .verificationCode(_, _, reply):
                                Button("Continue") { submitVerification(.code(code), to: reply) }
                                    .disabled(code.count != 6)
                            default:
                                EmptyView()
                            }
                        }
                    }
                }
                .alert(String(localized: "Incorrect verification code."), isPresented: $showsIncorrectCode) {
                    Button("OK", role: .cancel) { focusedField = .code }
                }
            }
        }

        private func submitCredentials(_ reply: (String, String) -> Void) {
            guard canSignIn else { return }
            focusedField = nil
            reply(accountName, password)
            password = ""
        }

        private func submitVerification(_ action: VerificationAction, to reply: (VerificationAction) -> Void) {
            if case let .code(value) = action, value.count != 6 { return }
            focusedField = nil
            reply(action)
            code = ""
        }
    }
#endif
