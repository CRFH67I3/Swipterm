import Combine
import Foundation
import GhosttyTerminal
import GhosttyTheme
import Perception
import SwiptermKit
import UIKit
import UserNotifications

nonisolated struct TerminalFailure: LocalizedError {
    let errorDescription: String?
}

@Perceptible
final class TerminalSession: Identifiable {
    private nonisolated static let outputDrainTimeout: TimeInterval = 1

    enum Phase: Equatable {
        case starting
        case running
        case finished(EndReason)
    }

    enum EndReason: Equatable {
        case exited(code: Int32)
        case signaled(Int32)
        case failed(String, id: UUID = UUID())
    }

    let id = UUID()
    let number: Int
    let shortcut: TerminalShortcut?
    #if DEBUG || SIDELOAD
        @PerceptionIgnored var preparedXcodeInstallation: XcodeInstallation.Input?
    #endif
    let state: TerminalViewState
    let extras: TerminalExtras
    let search: TerminalSearch
    let surfaceView: TerminalSurfaceView.SurfaceView

    private(set) var phase: Phase = .starting
    private(set) var hasVisibleOutput = false

    @PerceptionIgnored var onCleanExit: (() -> Void)?

    @PerceptionIgnored unowned let services: AppServices
    @PerceptionIgnored private let session: InMemoryTerminalSession
    @PerceptionIgnored private let relay: TerminalRelay
    @PerceptionIgnored private let startedAt = ProcessInfo.processInfo.systemUptime
    @PerceptionIgnored private var initialInput: Data?
    @PerceptionIgnored private var startTask: Task<Void, any Error>?
    @PerceptionIgnored private var isClosed = false
    @PerceptionIgnored private var cancellables: Set<AnyCancellable> = []

    init(number: Int, shortcut: TerminalShortcut?, initialInput: String?, services: AppServices) {
        self.number = number
        self.shortcut = shortcut
        self.initialInput = initialInput.map { Data($0.utf8) }
        self.services = services
        let relay = TerminalRelay()
        self.relay = relay
        session = InMemoryTerminalSession(
            write: { data in
                relay.sendInput(data)
            },
            resize: { viewport in
                relay.resize(columns: viewport.columns, rows: viewport.rows)
            }
        )
        session.setOutputBacklogHandler(highWater: 4 << 20, lowWater: 1 << 20) { isBacklogged in
            relay.setOutputBacklogged(isBacklogged)
        }
        state = TerminalAppearance.state(session: session, settings: services.settings)
        extras = TerminalExtras(state: state)
        search = TerminalSearch(terminal: state)

        let view = TerminalSurfaceView.SurfaceView(state: state, delegate: extras)
        view.pasteStaging = services.pasteStaging
        surfaceView = view

        extras.onDesktopNotification = { [weak self] title, body in
            self?.postSystemNotification(title: title, body: body)
        }
        NotificationCenter.default.publisher(for: AppSettings.terminalAppearanceDidChange)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)
    }

    var title: String {
        let trimmed = extras.title.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let name = shortcut?.name, !name.isEmpty {
            return name
        }
        return services.containers.activeContainer?.metadata.name ?? ""
    }

    func commandInput() -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        relay.setCommandInput(continuation)
        return stream
    }

    func endCommandInput() {
        relay.setCommandInput(nil)
    }

    func beginStart() {
        phase = .starting
        startTask = Task {
            #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                session.receive(StoreScreenshot.loginScreen)
                phase = .running
                hasVisibleOutput = true
                surfaceView.accessibilityIdentifier = "store-screenshot-terminal"
                surfaceView.isAccessibilityElement = true
            #else
                try await start()
            #endif
        }
    }

    func waitUntilStarted() async throws {
        guard let startTask else { throw CancellationError() }
        try await startTask.value
    }

    private func start() async throws {
        let session = session
        let relay = relay
        let system = services.system
        let console = system.console
        var consoleSubscription: UUID?
        defer {
            if let consoleSubscription {
                console.unsubscribe(consoleSubscription)
            }
        }
        do {
            if system.state != .running {
                var showedBootConsole = false
                if number == 1, system.state == .booting || system.state == .shuttingDown {
                    consoleSubscription = console.subscribe { [weak self] data in
                        guard !data.isEmpty else { return }
                        showedBootConsole = true
                        if self?.hasVisibleOutput == false {
                            self?.hasVisibleOutput = true
                        }
                        session.receive(data)
                    }
                }
                try await system.waitUntilRunning()
                if let id = consoleSubscription {
                    console.unsubscribe(id)
                    consoleSubscription = nil
                }
                if showedBootConsole {
                    session.receive(Data("\u{1B}[0m\u{1B}[2J\u{1B}[3J\u{1B}[H".utf8))
                }
            }
            guard !isClosed else { throw CancellationError() }
            let size = relay.size
            let handle = try await system.openSession(
                id: id,
                columns: size.columns,
                rows: size.rows,
                workingDirectory: shortcut?.effectiveDirectory,
                command: shortcut?.effectiveCommand
            )
            guard !isClosed else {
                handle.terminal.close()
                throw CancellationError()
            }
            relay.attach(handle.terminal, openedWith: size)
            phase = .running

            let terminal = handle.terminal
            let process = handle.process
            let inputStream = relay.inputStream
            let inputTask = Task.detached {
                for await data in inputStream {
                    await terminal.write(data)
                }
            }
            let outputTask = Task.detached { [weak self] in
                var isFirstOutput = true
                while !Task.isCancelled, let data = await terminal.read() {
                    await relay.waitWhileBacklogged()
                    guard !relay.isAborted else { break }
                    session.receive(data)
                    if isFirstOutput {
                        isFirstOutput = false
                        await self?.receivedFirstOutput()
                    }
                }
            }
            Task.detached { [weak self] in
                let termination = await process.termination
                inputTask.cancel()
                relay.releaseBacklogForExit()
                if termination == .exited(0) {
                    terminal.close()
                    await outputTask.value
                } else {
                    let drainDeadline = Task {
                        try await Task.sleep(seconds: Self.outputDrainTimeout)
                        outputTask.cancel()
                    }
                    await outputTask.value
                    drainDeadline.cancel()
                    terminal.close()
                }
                await self?.didTerminate(termination)
            }
        } catch {
            if !isClosed, !(error is CancellationError) {
                phase = .finished(.failed(error.diagnosticMessage))
            }
            throw error
        }
    }

    private func receivedFirstOutput() {
        if let initialInput {
            relay.sendInput(initialInput)
            self.initialInput = nil
        }
        hasVisibleOutput = true
    }

    func close() {
        isClosed = true
        startTask?.cancel()
        startTask = nil
        surfaceView.pasteStaging = nil
        surfaceView.setSurfaceVisible(false)
        surfaceView.syncFocus(isActive: false)
        relay.abort()?.close()
    }

    private func didTerminate(_ termination: ProcessTermination) {
        guard !isClosed else { return }
        let runtime = UInt64((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
        switch termination {
        case let .exited(code):
            session.finish(exitCode: UInt32(code), runtimeMilliseconds: runtime)
            phase = .finished(.exited(code: code))
            if code == 0 {
                onCleanExit?()
            }
        case let .signaled(signal):
            session.finish(exitCode: UInt32(128 + signal.rawValue), runtimeMilliseconds: runtime)
            phase = .finished(.signaled(signal.rawValue))
        }
        _ = relay.abort()
    }

    private func applySettings() {
        let controller = state.controller
        var issue: String?
        do {
            let theme = try TerminalAppearance.theme(services.settings)
            if theme != controller.theme, !controller.setTheme(theme) {
                issue = controller.lastConfigurationIssue
            }
        } catch {
            issue = error.diagnosticMessage
        }
        let font = TerminalAppearance.fontConfiguration(services.settings)
        if font != controller.terminalConfiguration, !controller.setTerminalConfiguration(font),
           let fontIssue = controller.lastConfigurationIssue
        {
            issue = [issue, fontIssue].compactMap(\.self).joined(separator: "\n")
        }
        if services.sessionManager.activeSession === self {
            services.sessionManager.configurationIssue = issue
        }
    }

    private func postSystemNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    services.sessionManager.isNotificationAccessDenied = true
                    return
                }
                try await center.add(request)
            } catch {
                AlertState.report(String(localized: "Couldn’t Show Notification"), error: error)
            }
        }
    }
}

enum TerminalAppearance {
    static func state(session: InMemoryTerminalSession, settings: AppSettings) -> TerminalViewState {
        let appearance: TerminalTheme
        do {
            appearance = try theme(settings)
        } catch {
            AlertState.report(String(localized: "Ghostty Configuration"), error: error)
            appearance = .default
        }
        let state = TerminalViewState(
            configSource: .none,
            theme: appearance,
            terminalConfiguration: fontConfiguration(settings)
        )
        if let issue = state.controller.lastConfigurationIssue {
            AlertState.report(String(localized: "Ghostty Configuration"), error: TerminalFailure(errorDescription: issue))
        }
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        return state
    }

    static func theme(_ settings: AppSettings) throws -> TerminalTheme {
        try TerminalTheme(
            light: configuration(themeName: settings.lightTheme, customText: settings.lightConfig, title: "Light Custom Configuration"),
            dark: configuration(themeName: settings.darkTheme, customText: settings.darkConfig, title: "Dark Custom Configuration")
        )
    }

    private static func configuration(themeName: String, customText: String, title: String.LocalizationValue) throws -> TerminalConfiguration {
        if !themeName.isEmpty {
            guard let theme = GhosttyThemeCatalog.theme(named: themeName) else {
                throw TerminalFailure(errorDescription: "Unknown Ghostty theme: \(themeName)")
            }
            return theme.toTerminalConfiguration()
        }
        var options: [(String, String)] = []
        for (index, rawLine) in customText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let separator = line.firstIndex(of: "="), separator != line.startIndex else {
                let reason = String(localized: "Expected a setting in the form “key = value” on line \(index + 1).")
                throw TerminalFailure(errorDescription: "\(String(localized: title))\n\(reason)")
            }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            options.append((key, value))
        }
        return TerminalConfiguration { builder in
            for (key, value) in options {
                builder.withCustom(key, value)
            }
        }
    }

    static func fontConfiguration(_ settings: AppSettings) -> TerminalConfiguration {
        #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
            let size = ProcessInfo.processInfo.environment["SWIPTERM_SCREENSHOT_FONT_SIZE"].flatMap(Float.init) ?? Float(settings.fontSize)
        #else
            let size = Float(settings.fontSize)
        #endif
        let family = settings.fontFamily
        return TerminalConfiguration { builder in
            if !family.isEmpty {
                builder.withFontFamily(family)
            }
            builder.withFontSize(size)
            #if SWIPTERM_STORE_SCREENSHOTS && targetEnvironment(simulator)
                builder.withCursorStyle(.block)
                builder.withCursorStyleBlink(false)
            #endif
        }
    }
}

private final nonisolated class TerminalRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var currentTerminal: (any TerminalEndpoint)?
    private var currentSize = TerminalSize(columns: 80, rows: 24)
    private var backlogged = false
    private var aborted = false
    private var drainingExit = false
    private var backlogWaiter: CheckedContinuation<Void, Never>?

    let inputStream: AsyncStream<Data>
    private let inputContinuation: AsyncStream<Data>.Continuation
    private var commandInput: AsyncStream<Data>.Continuation?

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        inputStream = stream
        inputContinuation = continuation
    }

    var size: TerminalSize {
        lock.withLock { currentSize }
    }

    var isAborted: Bool {
        lock.withLock { aborted }
    }

    func sendInput(_ data: Data) {
        let destination = lock.withLock {
            currentTerminal != nil && !aborted ? commandInput ?? inputContinuation : nil
        }
        destination?.yield(data)
    }

    func setCommandInput(_ input: AsyncStream<Data>.Continuation?) {
        let previous = lock.withLock {
            defer { commandInput = input }
            return commandInput
        }
        previous?.finish()
    }

    func resize(columns: UInt16, rows: UInt16) {
        let size = TerminalSize(columns: columns, rows: rows)
        let terminal = lock.withLock {
            currentSize = size
            return currentTerminal
        }
        terminal?.resize(size)
    }

    func setOutputBacklogged(_ isBacklogged: Bool) {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            backlogged = isBacklogged
            guard !isBacklogged, let waiter = backlogWaiter else { return nil }
            backlogWaiter = nil
            return waiter
        }
        waiter?.resume()
    }

    func waitWhileBacklogged() async {
        let needsWait = lock.withLock { backlogged && !aborted && !drainingExit }
        guard needsWait else { return }
        await withCheckedContinuation { continuation in
            let shouldResume = lock.withLock {
                guard backlogged, !aborted, !drainingExit else { return true }
                backlogWaiter = continuation
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func releaseBacklogForExit() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            drainingExit = true
            backlogged = false
            defer { backlogWaiter = nil }
            return backlogWaiter
        }
        waiter?.resume()
    }

    func attach(_ terminal: any TerminalEndpoint, openedWith size: TerminalSize) {
        let currentSize = lock.withLock {
            currentTerminal = terminal
            return self.currentSize
        }
        if currentSize != size {
            terminal.resize(currentSize)
        }
    }

    func abort() -> (any TerminalEndpoint)? {
        inputContinuation.finish()
        setCommandInput(nil)
        let (terminal, waiter) = lock.withLock {
            aborted = true
            backlogged = false
            defer {
                currentTerminal = nil
                backlogWaiter = nil
            }
            return (currentTerminal, backlogWaiter)
        }
        waiter?.resume()
        return terminal
    }
}
