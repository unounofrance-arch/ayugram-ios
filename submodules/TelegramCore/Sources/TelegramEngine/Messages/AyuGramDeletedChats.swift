import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// A chat whose whole history was deleted while Save Deleted Messages kept copies of it. Its
/// kept messages are not pruned until the chat is removed from this list.
public struct AyuGramDeletedChat: Codable, Equatable {
    public let peerId: Int64
    public var title: String
    public var deletedAt: Int32

    public init(peerId: Int64, title: String, deletedAt: Int32) {
        self.peerId = peerId
        self.title = title
        self.deletedAt = deletedAt
    }
}

private struct AyuGramDeletedChats: Codable {
    var chats: [AyuGramDeletedChat]
}

private struct AyuGramKeptPeers: Codable {
    var peers: [Int64]
}

private let ayuGramDeletedChatsKey = applicationSpecificPreferencesKey(0x415957)
private let ayuGramKeptPeersKey = applicationSpecificPreferencesKey(0x415958)

/// Fewer deletions than this never mean "the chat was deleted".
private let ayuGramDeletedChatMinimum = 3
/// How many of the newest messages must all be kept copies.
private let ayuGramDeletedChatScanLimit = 200

private func ayuGramLoadDeletedChats(_ transaction: Transaction) -> AyuGramDeletedChats {
    transaction.getPreferencesEntry(key: ayuGramDeletedChatsKey)?.get(AyuGramDeletedChats.self) ?? AyuGramDeletedChats(chats: [])
}

private func ayuGramLoadKeptPeers(_ transaction: Transaction) -> [Int64] {
    transaction.getPreferencesEntry(key: ayuGramKeptPeersKey)?.get(AyuGramKeptPeers.self)?.peers ?? []
}

func ayuGramNoteKeptPeers(transaction: Transaction, peerIds: Set<PeerId>) {
    guard !peerIds.isEmpty else {
        return
    }
    var peers = ayuGramLoadKeptPeers(transaction)
    var changed = false
    for peerId in peerIds where !peers.contains(peerId.toInt64()) {
        peers.append(peerId.toInt64())
        changed = true
    }
    if changed {
        transaction.setPreferencesEntry(key: ayuGramKeptPeersKey, value: PreferencesEntry(AyuGramKeptPeers(peers: peers)))
    }
}

func ayuGramDeletedChatPeers(transaction: Transaction) -> Set<Int64> {
    Set(ayuGramLoadDeletedChats(transaction).chats.map { $0.peerId })
}

/// Called after a remote deletion kept copies: when the newest messages of a chat are all kept
/// copies, the chat lost its history and is listed as a deleted chat.
func ayuGramFlagDeletedChats(transaction: Transaction, retained: [MessageId]) {
    guard AyuGramSettings.shared.snapshot.messageHistory else {
        return
    }
    var list = ayuGramLoadDeletedChats(transaction)
    var changed = false
    let now = Int32(Date().timeIntervalSince1970)
    for (peerId, ids) in Dictionary(grouping: retained, by: { $0.peerId }) where ids.count >= ayuGramDeletedChatMinimum {
        var hasLiveMessage = false
        transaction.scanTopMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, limit: ayuGramDeletedChatScanLimit) { message in
            if !message.flags.contains(.AyuLocallyDeleted) {
                hasLiveMessage = true
            }
            return !hasLiveMessage
        }
        guard !hasLiveMessage else {
            continue
        }
        let title = String((transaction.getPeer(peerId)?.debugDisplayTitle ?? "").prefix(256))
        if let index = list.chats.firstIndex(where: { $0.peerId == peerId.toInt64() }) {
            list.chats[index].deletedAt = now
            if !title.isEmpty {
                list.chats[index].title = title
            }
        } else {
            list.chats.append(AyuGramDeletedChat(peerId: peerId.toInt64(), title: title, deletedAt: now))
        }
        if case .notIncluded = transaction.getPeerChatListInclusion(peerId) {
            transaction.updatePeerChatListInclusion(peerId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
        }
        changed = true
    }
    if changed {
        transaction.setPreferencesEntry(key: ayuGramDeletedChatsKey, value: PreferencesEntry(list))
    }
}

/// The kept copies of a chat, oldest first.
private func ayuGramDeletedCopies(_ transaction: Transaction, peerId: PeerId) -> [Message] {
    var messages: [Message] = []
    transaction.scanTopMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, limit: Int.max) { message in
        if message.flags.contains(.AyuLocallyDeleted) {
            messages.append(message)
        }
        return true
    }
    return messages.reversed()
}

public extension TelegramEngine {
    /// Deleted chats, newest first, with the number of kept messages and the chat if still known.
    func ayuGramDeletedChats() -> Signal<[(chat: AyuGramDeletedChat, peer: EnginePeer?, count: Int)], NoError> {
        return self.account.postbox.preferencesView(keys: [ayuGramDeletedChatsKey])
        |> mapToSignal { _ -> Signal<[(chat: AyuGramDeletedChat, peer: EnginePeer?, count: Int)], NoError> in
            return self.account.postbox.transaction { transaction in
                ayuGramLoadDeletedChats(transaction).chats.sorted(by: { $0.deletedAt > $1.deletedAt }).map { chat in
                    let peerId = PeerId(chat.peerId)
                    return (chat, transaction.getPeer(peerId).map(EnginePeer.init), ayuGramDeletedCopies(transaction, peerId: peerId).count)
                }
            }
        }
    }

    /// Chats that hold kept deleted messages, most recent first, with their texts and a
    /// lowercased search key per message.
    func ayuGramKeptDeletedChats() -> Signal<[(peerId: EnginePeer.Id, peer: EnginePeer?, count: Int, deletedAt: Int32, texts: [(text: String, key: String)])], NoError> {
        return self.account.postbox.transaction { transaction in
            var ids = ayuGramLoadKeptPeers(transaction)
            for chat in ayuGramLoadDeletedChats(transaction).chats where !ids.contains(chat.peerId) {
                ids.append(chat.peerId)
            }
            var result: [(peerId: EnginePeer.Id, peer: EnginePeer?, count: Int, deletedAt: Int32, texts: [(text: String, key: String)])] = []
            var remaining: [Int64] = []
            for id in ids {
                let peerId = PeerId(id)
                let copies = ayuGramDeletedCopies(transaction, peerId: peerId)
                guard !copies.isEmpty else {
                    continue
                }
                remaining.append(id)
                let deletedAt = copies.compactMap { $0.ayuHistory?.deletedAt }.max() ?? copies.last?.timestamp ?? 0
                let texts = copies.reversed().map { message -> (text: String, key: String) in
                    let author = message.author?.debugDisplayTitle ?? ""
                    let username = message.author?.addressName ?? ""
                    let body = String(message.text.prefix(300))
                    let text = author.isEmpty ? body : author + ": " + body
                    return (text, (author + " @" + username + " " + body).lowercased())
                }
                result.append((peerId, transaction.getPeer(peerId).map(EnginePeer.init), copies.count, deletedAt, texts))
            }
            if remaining.count != ayuGramLoadKeptPeers(transaction).count {
                transaction.setPreferencesEntry(key: ayuGramKeptPeersKey, value: remaining.isEmpty ? nil : PreferencesEntry(AyuGramKeptPeers(peers: remaining)))
            }
            return result.sorted(by: { $0.deletedAt > $1.deletedAt })
        }
    }

    /// The kept deleted messages of a chat as history records, newest first.
    func ayuGramKeptDeletedEntries(peerId: EnginePeer.Id) -> Signal<[AyuGramHistoryEntry], NoError> {
        return self.account.postbox.transaction { transaction in
            let peerTitle = String((transaction.getPeer(peerId)?.debugDisplayTitle ?? "").prefix(256))
            return ayuGramDeletedCopies(transaction, peerId: peerId).reversed().map { message -> AyuGramHistoryEntry in
                var text = message.text
                if text.isEmpty {
                    for media in message.media {
                        if media is TelegramMediaImage {
                            text = "🖼"
                        } else if let file = media as? TelegramMediaFile {
                            text = file.isVoice ? "🎤" : file.isInstantVideo || file.isVideo ? "📹" : file.isSticker ? "🏷" : "📎 " + (file.fileName ?? "")
                        }
                        if !text.isEmpty {
                            break
                        }
                    }
                }
                return AyuGramHistoryEntry(peerId: peerId.toInt64(), messageId: message.id.id, peerTitle: peerTitle, author: String((message.author?.debugDisplayTitle ?? "").prefix(256)), text: text, event: "deleted", timestamp: message.ayuHistory?.deletedAt ?? message.timestamp, photoFileName: nil, photoResourceId: nil, authorId: message.author?.id.toInt64(), messageTimestamp: message.timestamp, mediaKind: nil, mediaTitle: nil, updatedText: nil)
            }
        }
    }

    func ayuGramDeleteKeptMessage(peerId: EnginePeer.Id, messageId: Int32) -> Signal<Void, NoError> {
        return self.account.postbox.transaction { transaction in
            let id = MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: messageId)
            if let message = transaction.getMessage(id), message.flags.contains(.AyuLocallyDeleted) {
                transaction.deleteMessages([id], forEachMedia: { _ in })
            }
        }
    }

    /// The kept messages of a deleted chat, oldest first.
    func ayuGramDeletedChatMessages(peerId: EnginePeer.Id) -> Signal<[EngineMessage], NoError> {
        return self.account.postbox.transaction { transaction in
            ayuGramDeletedCopies(transaction, peerId: peerId).map(EngineMessage.init)
        }
    }

    /// Removes a chat from the list. With `deleteMessages` its kept copies go too; otherwise they
    /// stay in the chat like other deleted messages.
    func ayuGramForgetDeletedChat(peerId: EnginePeer.Id, deleteMessages: Bool) -> Signal<Void, NoError> {
        return self.account.postbox.transaction { transaction in
            var list = ayuGramLoadDeletedChats(transaction)
            list.chats.removeAll { $0.peerId == peerId.toInt64() }
            transaction.setPreferencesEntry(key: ayuGramDeletedChatsKey, value: list.chats.isEmpty ? nil : PreferencesEntry(list))
            if deleteMessages {
                transaction.deleteMessages(ayuGramDeletedCopies(transaction, peerId: peerId).map { $0.id }, forEachMedia: { _ in })
            }
        }
    }
}
