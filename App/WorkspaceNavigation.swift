import SwiftUI

/// Keep a destination's source mounted, including its scroll position, board
/// selection and local drill state. Only the top destination accepts input.
@MainActor @Observable
final class WorkspaceNavigation {
    fileprivate struct Page: Identifiable {
        let id = UUID()
        let owner: UUID
        let content: AnyView
        let reset: () -> Void
    }

    fileprivate private(set) var pages: [Page] = []
    var isEmpty: Bool { pages.isEmpty }

    fileprivate func show(_ view: some View, owner: UUID, reset: @escaping () -> Void) {
        remove(owner)
        pages.append(Page(owner: owner, content: AnyView(view), reset: reset))
    }

    fileprivate func remove(_ owner: UUID) {
        guard let index = pages.firstIndex(where: { $0.owner == owner }) else { return }
        pages.removeSubrange(index...)
    }

    func returnToRoot() {
        while let top = pages.last { close(top.id) }
    }

    fileprivate func close(_ id: UUID) {
        // A stale shortcut must never pop a newer destination.
        guard let page = pages.last, page.id == id else { return }
        pages.removeLast()
        page.reset()
    }
}

extension EnvironmentValues {
    @Entry fileprivate var workspace: WorkspaceNavigation?
    @Entry var closeWorkspace: @MainActor () -> Void = {}
}

private struct WorkspaceDestination<ID: Equatable, Destination: View>: ViewModifier {
    let selection: ID?
    let reset: () -> Void
    @ViewBuilder let destination: () -> Destination
    @State private var owner = UUID()
    @Environment(\.workspace) private var workspace

    func body(content: Content) -> some View {
        content
            .onChange(of: selection, initial: true) {
                if selection == nil { workspace?.remove(owner) }
                else { workspace?.show(destination(), owner: owner, reset: reset) }
            }
            .onDisappear { workspace?.remove(owner) }
    }
}

private struct WorkspaceHost: ViewModifier {
    let navigation: WorkspaceNavigation

    func body(content: Content) -> some View {
        content.workspaceCovered(!navigation.isEmpty)
            .overlay {
                ForEach(navigation.pages) { page in
                    page.content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Desk.base)
                        .environment(\.closeWorkspace, { [weak navigation, id = page.id] in navigation?.close(id) })
                        .workspaceCovered(navigation.pages.last?.id != page.id)
                }
            }
            .environment(\.workspace, navigation)
    }
}

extension View {
    func workspaceDestination(isPresented: Binding<Bool>,
                              @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(WorkspaceDestination(selection: isPresented.wrappedValue ? true : nil,
                                      reset: { isPresented.wrappedValue = false }, destination: content))
    }

    func workspaceDestination<Item: Identifiable>(item: Binding<Item?>,
                                                 @ViewBuilder content: @escaping (Item) -> some View) -> some View {
        let selected = item.wrappedValue
        return modifier(WorkspaceDestination(selection: selected?.id, reset: { item.wrappedValue = nil }) {
            if let selected { content(selected) }
        })
    }

    func workspaceHost(_ navigation: WorkspaceNavigation) -> some View {
        modifier(WorkspaceHost(navigation: navigation))
    }

    func workspaceCovered(_ covered: Bool) -> some View {
        disabled(covered)
            .allowsHitTesting(!covered)
            .accessibilityHidden(true, isEnabled: covered)
            .opacity(covered ? 0 : 1)
    }
}
