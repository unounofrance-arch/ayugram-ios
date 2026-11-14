import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi

/// How a peek ended. `bridge` is the other account whose view made the status visible; nil means
/// the status came from briefly opening this account's own last seen setting.
public enum AyuPeekOnlineResult: Equatable {
    case peeked(bridge: String?)
    case alreadyVisible
    case hidden
}

// MARK: - Reading a presence out of a users.getUsers answer

private func ayuPeekPresence(_ users: [Api.User], peerId: PeerId) -> TelegramUserPresence? {
    users.first { $0.peerId == peerId }.flatMap { TelegramUserPresence(apiUser: $0) }
}

/// An exact time is shown only for a live "online" or an explicit timestamp; anything rounded is
/// not what the user asked for.
private func ayuPeekIsExact(_ presence: TelegramUserPresence?) -> Bool {
    guard let presence, case .present = presence.status else {
        return false
    }
    return true
}

private func ayuPeekIsHiddenByMe(_ presence: TelegramUserPresence?) -> Bool {
    guard let presence else {
        return false
    }
    switch presence.status {
    case let .recently(isHidden), let .lastWeek(isHidden), let .lastMonth(isHidden):
        return isHidden
    default:
        return false
    }
}

/// Runs `signal` to completion and yields a single void, whatever it emitted.
private func ayuPeekDrain(_ signal: Signal<Void, NoError>) -> Signal<Void, NoError> {
    signal |> reduceLeft(value: Void(), f: { _, _ in Void() })
}

private func ayuPeekStore(account: Account, peerId: PeerId, presence: TelegramUserPresence) -> Signal<Void, NoError> {
    account.postbox.transaction { transaction in
        transaction.updatePeerPresencesInternal(presences: [peerId: presence], merge: { _, updated in updated })
    }
}

/// Asks the server for `peerId` through `account`, by access hash and, failing that, by username.
private func ayuPeekFetch(account: Account, peerId: PeerId, username: String?) -> Signal<TelegramUserPresence?, NoError> {
    let request: Signal<[Api.User], NoError> = account.postbox.transaction { transaction -> Api.InputUser? in
        transaction.getPeer(peerId).flatMap { apiInputUser($0) }
    }
    |> mapToSignal { inputUser -> Signal<[Api.User], NoError> in
        if let inputUser {
            return account.network.request(Api.functions.users.getUsers(id: [inputUser]))
            |> `catch` { _ in .single([]) }
        }
        guard let username, !username.isEmpty else {
            return .single([])
        }
        return account.network.request(Api.functions.contacts.resolveUsername(flags: 0, username: username, referer: nil))
        |> map { result -> [Api.User] in
            switch result {
            case let .resolvedPeer(data):
                return data.users
            }
        }
        |> `catch` { _ in .single([]) }
    }
    return request |> map { ayuPeekPresence($0, peerId: peerId) }
}

private func ayuPeekAccountName(_ account: Account) -> Signal<String, NoError> {
    account.postbox.transaction { transaction -> String in
        guard let user = transaction.getPeer(account.peerId) as? TelegramUser else {
            return ""
        }
        let name = [user.firstName, user.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? (user.username ?? "") : name
    }
}

// MARK: - Opening the status for one request

/// Reads the current presence rules, opens the status to everybody for a single request, and
/// restores the previous rules whether that request succeeded or not.
private func ayuPeekByInversion(account: Account, peerId: PeerId) -> Signal<TelegramUserPresence?, NoError> {
    let rules = account.network.request(Api.functions.account.getPrivacy(key: .inputPrivacyKeyStatusTimestamp))
    |> map(Optional.init)
    |> `catch` { _ -> Signal<Api.account.PrivacyRules?, NoError> in .single(nil) }

    return rules
    |> mapToSignal { result -> Signal<TelegramUserPresence?, NoError> in
        guard let result else {
            return .single(nil)
        }
        var peers: [SelectivePrivacyPeer] = []
        let original: SelectivePrivacySettings
        switch result {
        case let .privacyRules(data):
            peers.append(contentsOf: data.users.map { SelectivePrivacyPeer(peer: TelegramUser(user: $0), participantCount: nil) })
            peers.append(contentsOf: data.chats.compactMap { parseTelegramGroupOrChannel(chat: $0).map { SelectivePrivacyPeer(peer: $0, participantCount: nil) } })
            var byId: [PeerId: SelectivePrivacyPeer] = [:]
            for peer in peers {
                byId[peer.peer.id] = peer
            }
            original = SelectivePrivacySettings(apiRules: data.rules, peers: byId)
        }

        let cachePeers = account.postbox.transaction { transaction in
            updatePeersCustom(transaction: transaction, peers: peers.map { $0.peer }, update: { _, updated in updated })
        }
        let open = _internal_updateSelectiveAccountPrivacySettings(account: account, type: .presence, settings: .enableEveryone(disableFor: [:]))
        let restore = _internal_updateSelectiveAccountPrivacySettings(account: account, type: .presence, settings: original)

        return ayuPeekDrain(cachePeers)
        |> mapToSignal { _ in ayuPeekDrain(open) }
        |> mapToSignal { _ in ayuPeekFetch(account: account, peerId: peerId, username: nil) |> take(1) }
        |> mapToSignal { presence in
            ayuPeekDrain(restore) |> map { _ in presence }
        }
    }
}

// MARK: - Entry point

private struct AyuPeekBridge {
    let account: Account
    let label: Signal<String, NoError>
}

/// The first bridge that can see an exact status, with the name to report it under.
private func ayuPeekThroughBridges(_ bridges: ArraySlice<AyuPeekBridge>, peerId: PeerId, username: String?) -> Signal<(TelegramUserPresence, String)?, NoError> {
    guard let bridge = bridges.first else {
        return .single(nil)
    }
    return ayuPeekFetch(account: bridge.account, peerId: peerId, username: username)
    |> take(1)
    |> mapToSignal { presence -> Signal<(TelegramUserPresence, String)?, NoError> in
        guard let presence, ayuPeekIsExact(presence) else {
            return ayuPeekThroughBridges(bridges.dropFirst(), peerId: peerId, username: username)
        }
        return bridge.label
        |> map { name -> (TelegramUserPresence, String)? in (presence, name) }
    }
}

func _internal_ayuPeekOnline(account: Account, peerId: PeerId, bridges: [Account]) -> Signal<AyuPeekOnlineResult, NoError> {
    guard peerId.namespace == Namespaces.Peer.CloudUser, peerId != account.peerId else {
        return .single(.hidden)
    }

    let username = account.postbox.transaction { transaction -> String? in
        (transaction.getPeer(peerId) as? TelegramUser)?.addressName
    }

    return username
    |> mapToSignal { username -> Signal<AyuPeekOnlineResult, NoError> in
        let candidates = bridges
            .filter { $0.peerId != account.peerId && $0.peerId != peerId }
            .map { AyuPeekBridge(account: $0, label: ayuPeekAccountName($0)) }

        return ayuPeekFetch(account: account, peerId: peerId, username: nil)
        |> take(1)
        |> mapToSignal { own -> Signal<AyuPeekOnlineResult, NoError> in
            // Own view already shows an exact time: nothing to hide, nothing to borrow.
            if let own, ayuPeekIsExact(own) {
                return ayuPeekStore(account: account, peerId: peerId, presence: own)
                |> map { _ in .alreadyVisible }
            }

            return ayuPeekThroughBridges(candidates[...], peerId: peerId, username: username)
            |> mapToSignal { bridged -> Signal<AyuPeekOnlineResult, NoError> in
                if let (presence, name) = bridged {
                    return ayuPeekStore(account: account, peerId: peerId, presence: presence)
                    |> map { _ in .peeked(bridge: name) }
                }
                // No bridge saw it either. Only a status this account hid itself can be opened
                // by briefly lifting that setting.
                guard ayuPeekIsHiddenByMe(own) else {
                    return .single(.hidden)
                }
                return ayuPeekByInversion(account: account, peerId: peerId)
                |> mapToSignal { presence -> Signal<AyuPeekOnlineResult, NoError> in
                    guard let presence, ayuPeekIsExact(presence) else {
                        return .single(.hidden)
                    }
                    return ayuPeekStore(account: account, peerId: peerId, presence: presence)
                    |> map { _ in .peeked(bridge: nil) }
                }
            }
        }
    }
}
