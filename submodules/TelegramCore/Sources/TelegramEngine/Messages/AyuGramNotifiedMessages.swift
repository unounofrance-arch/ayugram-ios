import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// What a notification showed about a message. A message deleted before the app or the
/// notification service synced it never reaches the database, so this record is the only copy
/// Save Deleted Messages can keep.
private struct AyuGramNotifiedMessage: Codable, Equatable {
    var peerId: Int64
    var messageId: Int32
    var threadId: Int64?
    var authorId: Int64?
    var timestamp: Int32
    var text: String
    /// The notification's raw `attachb64` payload, parsed back into media on restore.
    var attachment: Data?
}

private struct AyuGramNotifiedMessageList: Codable {
    var entries: [AyuGramNotifiedMessage]
}

private func ayuGramNotifiedKey() -> ItemCacheEntryId {
    ItemCacheEntryId(collectionId: 120, key: ValueBoxKey("notified"))
}

/// Deletions follow their notification within minutes; the cap keeps the extension's writes cheap.
private let ayuGramNotifiedLimit = 200
private let ayuGramNotifiedLifetime: Int32 = 2 * 24 * 60 * 60
private let ayuGramNotifiedTextLimit = 4096

private func ayuGramLoadNotified(_ transaction: Transaction) -> AyuGramNotifiedMessageList {
    transaction.retrieveItemCacheEntry(id: ayuGramNotifiedKey())?.get(AyuGramNotifiedMessageList.self) ?? AyuGramNotifiedMessageList(entries: [])
}

private func ayuGramStoreNotified(_ transaction: Transaction, _ list: AyuGramNotifiedMessageList) {
    if let entry = CodableEntry(list) {
        transaction.putItemCacheEntry(id: ayuGramNotifiedKey(), entry: entry)
    }
}

/// Called by the notification service for every message notification it shows.
public func _internal_ayuGramRememberNotifiedMessage(transaction: Transaction, id: MessageId, threadId: Int64?, authorId: PeerId?, text: String, attachment: Data?) {
    guard AyuGramSettings.shared.snapshot.messageHistory, id.namespace == Namespaces.Message.Cloud, id.peerId.namespace != Namespaces.Peer.SecretChat else {
        return
    }
    guard !text.isEmpty || attachment != nil else {
        return
    }
    let now = Int32(Date().timeIntervalSince1970)
    var list = ayuGramLoadNotified(transaction)
    list.entries.removeAll { $0.timestamp < now - ayuGramNotifiedLifetime || ($0.peerId == id.peerId.toInt64() && $0.messageId == id.id) }
    list.entries.append(AyuGramNotifiedMessage(peerId: id.peerId.toInt64(), messageId: id.id, threadId: threadId, authorId: authorId?.toInt64(), timestamp: now, text: String(text.prefix(ayuGramNotifiedTextLimit)), attachment: attachment))
    if list.entries.count > ayuGramNotifiedLimit {
        list.entries.removeFirst(list.entries.count - ayuGramNotifiedLimit)
    }
    ayuGramStoreNotified(transaction, list)
}

/// Puts messages that were only ever seen in a notification back into the database, so the
/// deletion that follows keeps them like any other message. Each record is used once.
@discardableResult
private func ayuGramRestoreNotified(transaction: Transaction, matching: (AyuGramNotifiedMessage) -> Bool) -> [MessageId] {
    guard AyuGramSettings.shared.snapshot.messageHistory else {
        return []
    }
    var list = ayuGramLoadNotified(transaction)
    let matches = list.entries.filter(matching)
    guard !matches.isEmpty else {
        return []
    }
    var restored: [MessageId] = []
    var messages: [StoreMessage] = []
    for entry in matches {
        let id = MessageId(peerId: PeerId(entry.peerId), namespace: Namespaces.Message.Cloud, id: entry.messageId)
        guard transaction.getMessage(id) == nil else {
            continue
        }
        let media = entry.attachment.flatMap { _internal_parseMediaAttachment(data: $0) }.map { [$0] } ?? []
        messages.append(StoreMessage(id: .Id(id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: entry.threadId, timestamp: entry.timestamp, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: entry.authorId.map { PeerId($0) }, text: entry.text, attributes: [], media: media))
        restored.append(id)
    }
    list.entries.removeAll(where: matching)
    ayuGramStoreNotified(transaction, list)
    let _ = transaction.addMessages(messages, location: .Random)
    return restored
}

func ayuGramRestoreNotifiedMessages(transaction: Transaction, ids: [MessageId]) {
    let keys = Set(ids.map { "\($0.peerId.toInt64()):\($0.id)" })
    ayuGramRestoreNotified(transaction: transaction, matching: { keys.contains("\($0.peerId):\($0.messageId)") })
}

/// Private chats and basic groups share one message id sequence per account, and their
/// deletions name only those ids.
func ayuGramRestoreNotifiedMessages(transaction: Transaction, globalIds: [Int32]) -> [MessageId] {
    let ids = Set(globalIds)
    return ayuGramRestoreNotified(transaction: transaction, matching: { entry in
        let namespace = PeerId(entry.peerId).namespace
        return (namespace == Namespaces.Peer.CloudUser || namespace == Namespaces.Peer.CloudGroup) && ids.contains(entry.messageId)
    })
}

/// Deletions the notification service applies itself (MESSAGE_DELETED pushes) keep messages
/// exactly like deletions the app receives.
public func _internal_ayuGramDeleteNotifiedMessages(transaction: Transaction, mediaBox: MediaBox, ids: [MessageId]) {
    ayuGramRestoreNotifiedMessages(transaction: transaction, ids: ids)
    ayuGramDeleteRemoteMessages(transaction: transaction, mediaBox: mediaBox, ids: ids)
}
