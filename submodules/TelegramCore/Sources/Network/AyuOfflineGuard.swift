import Foundation
import SGSimpleSettings
internal import TelegramApi
import SwiftSignalKit
import MtProtoKit

/// Keeps the account looking offline while Ghost Mode hides the online status.
///
/// Telegram marks a client online on any request that counts as user activity, so after such
/// a request this guard sends `account.updateStatus(offline: true)`. Requests that only read
/// data are ignored, otherwise every scroll would cost a status round-trip.
final class AyuOfflineGuard {
    weak var network: Network?

    private let queue = Queue()
    private let disposable = MetaDisposable()
    private var scheduled = false
    private var lastSentAt: Double = 0
    private static let minimumInterval: Double = 3.0

    /// Namespaces whose methods never make the client look online.
    private static let quietNamespaces: Set<String> = ["updates", "help", "langpack", "upload", "auth"]

    /// Method prefixes that only read data.
    private static let quietPrefixes = ["get", "search", "check", "resolve", "export", "fetch"]

    /// Methods that look like reads by name but count as activity on the server.
    private static let loudMethods: Set<String> = [
        "messages.getMessagesViews",
        "stories.incrementStoryViews",
        "messages.getBotCallbackAnswer",
        "messages.requestWebView",
        "messages.requestSimpleWebView",
        "messages.requestAppWebView",
        "messages.requestMainWebView",
        "messages.startBot",
        "channels.joinChannel",
        "messages.importChatInvite"
    ]

    /// Whether a method makes the client look online. The guard's own `account.updateStatus`
    /// is excluded, so reporting offline never schedules another report.
    static func isActivity(_ method: String) -> Bool {
        if method == "account.updateStatus" {
            return false
        }
        if loudMethods.contains(method) {
            return true
        }
        let parts = method.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else {
            return false
        }
        if quietNamespaces.contains(String(parts[0])) {
            return false
        }
        let name = String(parts[1])
        return !quietPrefixes.contains(where: { name.hasPrefix($0) })
    }

    func noteRequest(_ method: String) {
        guard AyuGramSettings.shared.snapshot.suppressOnline, AyuOfflineGuard.isActivity(method) else {
            return
        }
        self.queue.async { [weak self] in
            self?.schedule()
        }
    }

    private func schedule() {
        guard !self.scheduled else {
            return
        }
        self.scheduled = true
        let wait = max(0.5, self.lastSentAt + AyuOfflineGuard.minimumInterval - CFAbsoluteTimeGetCurrent())
        self.queue.after(wait) { [weak self] in
            self?.scheduled = false
            self?.reportOffline()
        }
    }

    private func reportOffline() {
        guard AyuGramSettings.shared.snapshot.suppressOnline, let network = self.network else {
            return
        }
        self.lastSentAt = CFAbsoluteTimeGetCurrent()
        self.disposable.set((network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        |> `catch` { _ -> Signal<Api.Bool, NoError> in
            return .single(.boolFalse)
        }).start())
    }
}
