import Perception
import SwiftUI
import UniformTypeIdentifiers

struct ReorderableSessionStack<Content: View>: View {
    let sessionManager: TerminalSessionManager
    let axis: Axis
    let spacing: CGFloat
    var edgeScroller: TabEdgeScroller?
    @ViewBuilder let content: (TerminalSession) -> Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        WithPerceptionTracking {
            if #available(iOS 27.0, *) {
                let container = stack {
                    ForEach(sessionManager.sessions, content: content)
                        .reorderable()
                }
                .reorderContainer(for: TerminalSession.self) { difference in
                    switch difference.destination.position {
                    case let .before(id):
                        sessionManager.moveSessions(difference.sources, before: id)
                    case .end:
                        sessionManager.moveSessions(difference.sources, before: nil)
                    }
                }
                if let edgeScroller {
                    container.onDropSessionUpdated { drop in
                        switch drop.phase {
                        case .entering, .active:
                            if drop.localSession != nil {
                                edgeScroller.update(at: drop.location)
                            }
                        default:
                            edgeScroller.stop()
                        }
                    }
                } else {
                    container
                }
            } else if #available(iOS 16, *) {
                if let edgeScroller {
                    stack {
                        ForEach(sessionManager.sessions) { session in
                            content(session).draggable(SessionDrag(id: session.id))
                        }
                    }
                    .onDrop(of: [SessionDrag.contentType], delegate: LegacyTabDrop(
                        edgeScroller: edgeScroller,
                        sessionManager: sessionManager,
                        spacing: spacing,
                        layoutDirection: layoutDirection
                    ))
                } else {
                    stack {
                        ForEach(sessionManager.sessions) { session in
                            content(session)
                                .draggable(SessionDrag(id: session.id))
                                .dropDestination(for: SessionDrag.self) { items, _ in
                                    withAnimation {
                                        sessionManager.moveSessions(Set(items.map(\.id)), onto: session.id)
                                    }
                                }
                        }
                    }
                }
            } else if let edgeScroller {
                stack {
                    ForEach(sessionManager.sessions) { session in
                        content(session).onDrag { SessionDrag(id: session.id).itemProvider }
                    }
                }
                .onDrop(of: [SessionDrag.contentType], delegate: LegacyTabDrop(
                    edgeScroller: edgeScroller,
                    sessionManager: sessionManager,
                    spacing: spacing,
                    layoutDirection: layoutDirection
                ))
            } else {
                stack {
                    ForEach(sessionManager.sessions) { session in
                        content(session)
                            .onDrag { SessionDrag(id: session.id).itemProvider }
                            .onDrop(of: [SessionDrag.contentType], isTargeted: nil) { providers in
                                SessionDrag.load(from: providers) { dragged in
                                    withAnimation {
                                        _ = sessionManager.moveSessions(dragged, onto: session.id)
                                    }
                                }
                                return true
                            }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stack(@ViewBuilder items: () -> some View) -> some View {
        if axis == .horizontal {
            HStack(spacing: spacing, content: items)
        } else {
            LazyVStack(spacing: spacing, content: items)
        }
    }
}

nonisolated struct SessionDrag: Codable {
    let id: UUID
    static let contentType = UTType(exportedAs: "io.nekohasekai.swipterm.session", conformingTo: .item)

    var itemProvider: NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.contentType.identifier, visibility: .ownProcess) { completion in
            do {
                try completion(JSONEncoder().encode(self), nil)
            } catch {
                completion(nil, error)
            }
            return nil
        }
        return provider
    }

    @MainActor
    static func load(from providers: [NSItemProvider], completion: @escaping @MainActor (Set<UUID>) -> Void) {
        var pending = providers.count
        var dragged = Set<UUID>()
        let receive: @MainActor @Sendable (Result<SessionDrag, any Error>) -> Void = { result in
            switch result {
            case let .success(item):
                dragged.insert(item.id)
                pending -= 1
                if pending == 0 {
                    completion(dragged)
                }
            case let .failure(error):
                AlertState.report(String(localized: "Couldn’t Move Session"), error: error, context: "Loading \(contentType.identifier) from the drag session")
            }
        }
        for provider in providers {
            _ = provider.loadDataRepresentation(forTypeIdentifier: contentType.identifier) { data, error in
                let result = Result {
                    if let error { throw error }
                    guard let data else {
                        throw CocoaError(.fileReadUnknown, userInfo: [
                            NSDebugDescriptionErrorKey: "NSItemProvider.loadDataRepresentation returned no data for \(contentType.identifier)",
                        ])
                    }
                    return try JSONDecoder().decode(SessionDrag.self, from: data)
                }
                Task { @MainActor in receive(result) }
            }
        }
    }
}

@available(iOS 16, *)
nonisolated extension SessionDrag: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType)
            .visibility(.ownProcess)
    }
}
