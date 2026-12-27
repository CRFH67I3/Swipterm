import GhosttyTerminal
import Perception
import SwiftUI

struct TerminalSessionContentView: View {
    let session: TerminalSession
    let isActive: Bool
    let isVisible: Bool
    let onClose: () -> Void

    @State private var alert: AlertState?
    @State private var isViewingOutput = false

    var body: some View {
        WithPerceptionTracking {
            ZStack {
                Color(session.extras.backgroundColor)
                    .ignoresSafeArea()
                TerminalSurfaceView(
                    surfaceView: session.surfaceView,
                    state: session.state,
                    isActive: isActive,
                    isVisible: isVisible
                )
                .padding(.horizontal, UIDevice.current.userInterfaceIdiom == .pad ? 4 : 0)
                if session.phase == .starting || session.phase == .running, !session.hasVisibleOutput || isEnablingJIT, !isBootFailed {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        if let startupStatus {
                            Text(startupStatus)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .environment(\.colorScheme, session.extras.backgroundColor.colorScheme)
                }
            }
            .accessibilityHidden(!isVisible)
            .alert($alert)
            .onChangeCompat(of: isVisible ? endReason : nil, initial: true) { reason in
                guard let reason, !isViewingOutput else {
                    alert = nil
                    return
                }
                #if DEBUG || SIDELOAD
                    if session.services.sessionManager.pendingToolInstallation?.sessionID == session.id {
                        isViewingOutput = true
                        return
                    }
                #endif
                alert = endAlert(for: reason)
            }
        }
    }

    private var isBootFailed: Bool {
        if case .failed = session.services.system.state {
            return true
        }
        return false
    }

    private var isEnablingJIT: Bool {
        #if DEBUG || SIDELOAD
            session.services.jit.isEnabling
        #else
            false
        #endif
    }

    private var startupStatus: LocalizedStringKey? {
        if isEnablingJIT {
            return "Enabling JIT…"
        }
        if session.services.system.state == .booting {
            return session.services.containers.activeContainer?.metadata.platform == .macOS ? "Starting macOS…" : "Starting Linux…"
        }
        if session.services.system.state == .shuttingDown {
            return "Shutting Down…"
        }
        return nil
    }

    private var endReason: TerminalSession.EndReason? {
        guard case let .finished(reason) = session.phase, reason != .exited(code: 0) else { return nil }
        return reason
    }

    private func endAlert(for reason: TerminalSession.EndReason) -> AlertState {
        let close = AlertState.Action(label: String(localized: "Close Session"), role: nil, perform: onClose)
        let message: String
        switch reason {
        case let .failed(error, _):
            let canClose = session.shortcut != nil || session.services.sessionManager.sessions.count > 1
            let poweroff = AlertState.Action(label: String(localized: "Poweroff"), role: .destructive, perform: session.services.system.shutDown)
            return AlertState(String(localized: "Couldn’t Start Session"), errorMessage: error, recoveryActions: [
                .init(label: String(localized: "Retry"), role: nil, perform: session.beginStart),
                canClose ? close : poweroff,
            ])
        case let .exited(code):
            message = "exit status \(code)"
        case let .signaled(signal):
            message = "signal \(signal)"
        }
        return AlertState(String(localized: "Session Ended"), errorMessage: message, recoveryActions: [
            close,
            .init(label: String(localized: "View Output"), role: nil) { isViewingOutput = true },
        ])
    }
}

extension TerminalColor {
    /// The appearance that reads well over this color.
    var colorScheme: ColorScheme {
        let luminance = 0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)
        return luminance < 128 ? .dark : .light
    }
}
