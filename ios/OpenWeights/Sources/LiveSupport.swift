import Network
import OpenWeightsKit
import UIKit

/// Live updates while the app is open (OpenWeightsKit LiveLink, server/src/live.ts): a socket
/// to the server only while in the foreground; when the assistant queues a change, the app
/// syncs within about a second. The other sync moments (launch, foreground, pull to refresh,
/// Sync now, after local changes and Health reads) stay as they were.
extension AppModel {
    /// Connects, unless already connected or in the background. Safe to call often: on
    /// foreground, at launch, and after each sync (which may have just made the account).
    func startLive() {
        guard liveTask == nil, onboarded, account != nil, UIApplication.shared.applicationState != .background else { return }
        if networkWatch == nil { networkWatch = NetworkWatch { [weak self] in self?.networkCameBack() } }
        let live = live
        liveTask = Task { [weak self] in
            let stop = await live.run { Task { @MainActor in self?.syncSoon() } }
            // Gave up (no account yet, a server without live updates): the next sync tries again.
            if stop != .cancelled { self?.liveTask = nil }
        }
    }

    /// The app went to the background: iOS would cut the socket anyway.
    func stopLive() {
        liveTask?.cancel()
        liveTask = nil
    }

    private func networkCameBack() {
        guard liveTask != nil else { return }
        let live = live
        Task { await live.nudge() }
    }
}

/// Calls back when the network comes back or changes (Wi-Fi to cellular): an open socket
/// may be on the old one, and a reconnect waiting out its backoff can go now.
final class NetworkWatch: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private var last: (satisfied: Bool, interfaces: [NWInterface.InterfaceType])?

    init(_ changed: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = (satisfied: path.status == .satisfied, interfaces: path.availableInterfaces.map(\.type))
            defer { self.last = now }
            // The first report is the network as it is, not a change.
            guard let last = self.last, now.satisfied, !last.satisfied || last.interfaces.first != now.interfaces.first else { return }
            DispatchQueue.main.async { changed() }
        }
        monitor.start(queue: DispatchQueue(label: "app.openweights.network"))
    }

    deinit { monitor.cancel() }
}
