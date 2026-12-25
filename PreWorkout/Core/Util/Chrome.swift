import SwiftUI
import Sentry
import UIKit

extension View {
    /// Opaque navigation bar so a pushed screen does not draw a second
    /// hairline over the bar that is still animating out.
    func appNavigationChrome() -> some View {
        toolbarBackground(.visible, for: .navigationBar)
    }

    /// Pin the tab bar visible on tab roots and on screens that hide the
    /// navigation bar. A cancelled interactive pop, a fast path reset or a
    /// sheet dismissal can otherwise leave the tab bar stuck hidden, even
    /// though this app never hides it itself.
    func keepsTabBarVisible(_ screen: String) -> some View {
        modifier(KeepsTabBarVisible(screen: screen))
    }

    /// Shared sheet chrome outside Live: same detents by default and a
    /// visible drag handle everywhere (Live sheets use `lvSheet` in
    /// LiveStyle.swift, which adds its dark background on top of this).
    /// Detent choice stays content-driven at the call site.
    func appSheet(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        self
            .presentationDetents(detents)
            .presentationDragIndicator(.visible)
    }

    /// Shared screen-refresh wiring, one place instead of copying the same
    /// four modifiers per screen: load on appear (unless `loadOnAppear` is
    /// false — screens that load via a guarded `.task` keep theirs),
    /// pull-to-refresh, and reloads when the outbox flushes or a Health
    /// sync lands. `pullToRefresh` defaults to `refresh`; the notification
    /// handlers default to no-ops for screens that only listen to one.
    func screenRefresh(
        loadOnAppear: Bool = true,
        refresh: @escaping () async -> Void,
        pullToRefresh: (() async -> Void)? = nil,
        onOutboxFlushed: (() async -> Void)? = nil,
        onHealthSync: (() async -> Void)? = nil,
        reloadOnDayChange: Bool = false
    ) -> some View {
        modifier(ScreenRefreshModifier(
            loadOnAppear: loadOnAppear,
            refresh: refresh,
            pullToRefresh: pullToRefresh,
            onOutboxFlushed: onOutboxFlushed,
            onHealthSync: onHealthSync,
            reloadOnDayChange: reloadOnDayChange
        ))
    }
}

private struct ScreenRefreshModifier: ViewModifier {
    let loadOnAppear: Bool
    let refresh: () async -> Void
    let pullToRefresh: (() async -> Void)?
    let onOutboxFlushed: (() async -> Void)?
    let onHealthSync: (() async -> Void)?
    /// Screens about "today" also reload on return to the foreground and at midnight.
    let reloadOnDayChange: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard loadOnAppear else { return }
                Task { await refresh() }
            }
            .refreshable { await (pullToRefresh ?? refresh)() }
            .onReceive(NotificationCenter.default.publisher(for: .outboxFlushed)) { _ in
                guard let onOutboxFlushed else { return }
                Task { await onOutboxFlushed() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .healthSyncDidUpdate)) { _ in
                guard let onHealthSync else { return }
                Task { await onHealthSync() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                guard reloadOnDayChange else { return }
                Task { await refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                guard reloadOnDayChange else { return }
                Task { await refresh() }
            }
    }
}

private struct KeepsTabBarVisible: ViewModifier {
    let screen: String

    func body(content: Content) -> some View {
        content
            .toolbar(.visible, for: .tabBar)
            .onAppear { crumb("appear") }
            .onDisappear { crumb("disappear") }
    }

    private func crumb(_ event: String) {
        let crumb = Breadcrumb(level: .info, category: "ui")
        crumb.message = "tabBar.visible"
        crumb.setData(value: screen, key: "screen")
        crumb.setData(value: event, key: "event")
        SentrySDK.addBreadcrumb(crumb)
    }
}
