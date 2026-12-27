import GhosttyTerminal
import Perception
import SwiftUI

struct ProvisioningView: View {
    let creation: ContainerCreation

    @Environment(AppSettings.self) private var settings
    @State private var terminal: SetupTerminal?
    @State private var alert: AlertState?

    var body: some View {
        WithPerceptionTracking {
            ZStack {
                backgroundColor
                    .ignoresSafeArea()
                if let terminal {
                    TerminalSurfaceView(
                        surfaceView: terminal.surfaceView,
                        state: terminal.state,
                        isActive: false,
                        isVisible: true
                    )
                }
                if terminal?.hasVisibleOutput != true, creation.state == .running {
                    ProgressView()
                        .controlSize(.large)
                }
            }
            .navigationTitle(Text(verbatim: creation.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarItemCompat(isPresent: creation.state == .running, placement: creation.activatesWhenFinished ? .cancellationAction : .primaryAction) {
                Button("Cancel", role: .cancel) {
                    creation.cancel()
                }
            }
            .alert($alert)
            .onChangeCompat(of: creation.state, initial: true) { state in
                guard case let .failed(message) = state else {
                    alert = nil
                    return
                }
                alert = AlertState(String(localized: "Couldn’t Create Container"), errorMessage: message, recoveryActions: [
                    AlertState.Action(label: String(localized: "Retry"), role: nil, perform: creation.start),
                    AlertState.Action(label: String(localized: "Cancel"), role: .cancel, perform: creation.cancel),
                ])
            }
            .onAppear {
                let terminal = SetupTerminal(creation: creation, settings: settings)
                terminal.attach()
                self.terminal = terminal
            }
            .onDisappear {
                terminal?.detach()
            }
        }
    }

    private var backgroundColor: Color {
        if let terminal {
            return Color(terminal.extras.backgroundColor)
        }
        return Color(uiColor: .systemBackground)
    }
}

@Perceptible
private final class SetupTerminal {
    let state: TerminalViewState
    let extras: TerminalExtras
    let surfaceView: TerminalSurfaceView.SurfaceView

    private(set) var hasVisibleOutput: Bool

    @PerceptionIgnored private let console: ConsoleBuffer
    @PerceptionIgnored private let session: InMemoryTerminalSession
    @PerceptionIgnored private var subscription: UUID?

    init(creation: ContainerCreation, settings: AppSettings) {
        let console = creation.console
        self.console = console
        hasVisibleOutput = !console.chunks.isEmpty
        session = InMemoryTerminalSession(
            write: { _ in },
            resize: { viewport in
                Task { @MainActor in
                    console.resize(columns: viewport.columns, rows: viewport.rows)
                }
            }
        )
        state = TerminalAppearance.state(session: session, settings: settings)
        extras = TerminalExtras(state: state)
        surfaceView = TerminalSurfaceView.SurfaceView(state: state, delegate: extras)
    }

    func attach() {
        let session = session
        subscription = console.subscribe { [weak self] data in
            session.receive(data)
            if self?.hasVisibleOutput == false {
                self?.hasVisibleOutput = true
            }
        }
    }

    func detach() {
        console.unsubscribe(subscription!)
        subscription = nil
        surfaceView.setSurfaceVisible(false)
    }
}
