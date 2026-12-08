import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// A scheduled message that Ghost Mode sent on the user's behalf: the chat shows it right away,
/// the server publishes it a few seconds later, and the local copy is removed once it lands.
public final class AyuGhostScheduleMessageAttribute: MessageAttribute {
    public init() {}
    public init(decoder: PostboxDecoder) {}
    public func encode(_ encoder: PostboxEncoder) {}
}

private let ayuGhostDelay: Int32 = 12
private let ayuGhostMirrorLifetime: Int32 = 5 * 60

/// A message shown in the chat while its scheduled twin has not been published yet.
private struct AyuGhostMirror: Codable, Equatable {
    var peerId: Int64
    var mirrorId: Int32
    var scheduleTime: Int32
    var createdAt: Int32
    var text: String
}

private struct AyuGhostMirrorList: Codable {
    var entries: [AyuGhostMirror]
}

/// Scheduled messages Ghost Mode published, waiting to be acknowledged in the chat.
private struct AyuGhostPublished: Codable {
    var ids: [MessageId]
}

private func ayuGhostMirrorListKey() -> ItemCacheEntryId {
    ItemCacheEntryId(collectionId: 122, key: ValueBoxKey("ghostMirrors"))
}

private func ayuGhostPublishedKey() -> ItemCacheEntryId {
    ItemCacheEntryId(collectionId: 122, key: ValueBoxKey("ghostPublished"))
}

private func ayuGhostLoadMirrors(_ transaction: Transaction) -> AyuGhostMirrorList {
    transaction.retrieveItemCacheEntry(id: ayuGhostMirrorListKey())?.get(AyuGhostMirrorList.self) ?? AyuGhostMirrorList(entries: [])
}

private func ayuGhostStoreMirrors(_ transaction: Transaction, _ list: AyuGhostMirrorList) {
    if let entry = CodableEntry(list) {
        transaction.putItemCacheEntry(id: ayuGhostMirrorListKey(), entry: entry)
    }
}

private func ayuGhostMirrorMessageId(_ mirror: AyuGhostMirror) -> MessageId {
    MessageId(peerId: PeerId(mirror.peerId), namespace: Namespaces.Message.Local, id: mirror.mirrorId)
}

/// Removes mirrors older than the lifetime; returns whether the list changed.
@discardableResult
private func ayuGhostDropExpired(_ transaction: Transaction, _ list: inout AyuGhostMirrorList, now: Int32) -> Bool {
    let stale = list.entries.filter { $0.createdAt < now - ayuGhostMirrorLifetime }
    guard !stale.isEmpty else {
        return false
    }
    transaction.deleteMessages(stale.map(ayuGhostMirrorMessageId), forEachMedia: nil)
    list.entries.removeAll { $0.createdAt < now - ayuGhostMirrorLifetime }
    return true
}

// MARK: - Outgoing messages

/// Applies the Ghost Mode sending options to a batch of outgoing messages: a muted
/// notification (silent sending) and, when the option is on and the chat allows it, a scheduled
/// delivery so the message does not reveal that the sender was online right now.
func ayuPrepareGhostSending(account: Account, peerId: PeerId, messages: [(Bool, EnqueueMessage)]) -> Signal<[(Bool, EnqueueMessage)], NoError> {
    let extra = AyuGramSettings.shared.extra
    let silent = extra.sendsSilently
    let schedule = extra.scheduleInGhost && AyuGramSettings.shared.snapshot.ghostMode
    guard silent || schedule, peerId.namespace != Namespaces.Peer.SecretChat else {
        return .single(messages)
    }
    return account.postbox.transaction { transaction -> Bool in
        guard schedule, peerId != account.peerId else {
            return false
        }
        // Bots answer scheduled messages immediately, which would break the illusion.
        if let user = transaction.getPeer(peerId) as? TelegramUser, user.botInfo != nil {
            return false
        }
        return true
    }
    |> map { canSchedule -> [(Bool, EnqueueMessage)] in
        let publishAt = Int32(Date().timeIntervalSince1970) + ayuGhostDelay
        return messages.map { transformed, message in
            return (transformed, message.withUpdatedAttributes { attributes in
                var attributes = attributes
                if silent, !attributes.contains(where: { $0 is NotificationInfoMessageAttribute }) {
                    attributes.append(NotificationInfoMessageAttribute(flags: .muted))
                }
                if canSchedule, !attributes.contains(where: { $0 is OutgoingScheduleInfoMessageAttribute || $0 is OutgoingQuickReplyMessageAttribute }) {
                    attributes.append(OutgoingScheduleInfoMessageAttribute(scheduleTime: publishAt, repeatPeriod: nil))
                    attributes.append(AyuGhostScheduleMessageAttribute())
                }
                return attributes
            })
        }
    }
}

/// Adds the local stand-ins for the scheduled messages in `ids`, so the chat shows them
/// immediately instead of only after the server publishes them.
func ayuCreateGhostMirrors(transaction: Transaction, accountPeerId: PeerId, ids: [MessageId]) {
    var pending: [Int64: (scheduledId: MessageId, publishAt: Int32, text: String)] = [:]
    var stored: [StoreMessage] = []
    let now = Int32(Date().timeIntervalSince1970)
    for id in ids where id.namespace == Namespaces.Message.ScheduledLocal {
        guard let message = transaction.getMessage(id), message.attributes.contains(where: { $0 is AyuGhostScheduleMessageAttribute }) else {
            continue
        }
        let publishAt = (message.attributes.first(where: { $0 is OutgoingScheduleInfoMessageAttribute }) as? OutgoingScheduleInfoMessageAttribute)?.scheduleTime ?? message.timestamp
        let attributes = message.attributes.filter { !($0 is OutgoingScheduleInfoMessageAttribute) && !($0 is AyuGhostScheduleMessageAttribute) && !($0 is OutgoingMessageInfoAttribute) }
        let uniqueId = Int64.random(in: Int64.min ... Int64.max)
        let tags = tagsForStoreMessage(incoming: false, attributes: attributes, media: message.media, textEntities: nil, isPinned: false).0
        stored.append(StoreMessage(peerId: id.peerId, namespace: Namespaces.Message.Local, customStableId: nil, globallyUniqueId: uniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: now, flags: [], tags: tags, globalTags: [], localTags: [], forwardInfo: message.forwardInfo.map(StoreMessageForwardInfo.init), authorId: accountPeerId, text: message.text, attributes: attributes, media: message.media))
        pending[uniqueId] = (id, publishAt, message.text)
    }
    guard !stored.isEmpty else {
        return
    }
    var list = ayuGhostLoadMirrors(transaction)
    ayuGhostDropExpired(transaction, &list, now: now)
    for (uniqueId, mirrorId) in transaction.addMessages(stored, location: .Random) {
        guard let (scheduledId, publishAt, text) = pending[uniqueId] else {
            continue
        }
        list.entries.append(AyuGhostMirror(peerId: scheduledId.peerId.toInt64(), mirrorId: mirrorId.id, scheduleTime: publishAt, createdAt: now, text: text))
    }
    ayuGhostStoreMirrors(transaction, list)
}

private let ayuGhostPublishedFlag = Atomic<Bool>(value: false)

func ayuHasGhostPublishedMessages() -> Bool {
    ayuGhostPublishedFlag.swap(false)
}

/// Removes the stand-ins of the messages the server has just published and remembers which
/// chats got a new message, so the chat list can be refreshed once.
func ayuConsumeGhostMirrors(transaction: Transaction, publishedIds: [MessageId]) -> [MessageId] {
    guard !publishedIds.isEmpty else {
        return publishedIds
    }
    var list = ayuGhostLoadMirrors(transaction)
    guard !list.entries.isEmpty else {
        return publishedIds
    }
    var changed = ayuGhostDropExpired(transaction, &list, now: Int32(Date().timeIntervalSince1970))
    var remaining: [MessageId] = []
    var consumed: [MessageId] = []
    for id in publishedIds.sorted() {
        guard let message = transaction.getMessage(id), !message.flags.contains(.Incoming) else {
            remaining.append(id)
            continue
        }
        let peerId = id.peerId.toInt64()
        let candidates = list.entries.indices.filter { list.entries[$0].peerId == peerId }
        // Prefer the stand-in with the same text; otherwise the oldest one in that chat.
        guard let index = candidates.first(where: { list.entries[$0].text == message.text }) ?? candidates.min(by: { list.entries[$0].createdAt < list.entries[$1].createdAt }) else {
            remaining.append(id)
            continue
        }
        consumed.append(ayuGhostMirrorMessageId(list.entries[index]))
        list.entries.remove(at: index)
        changed = true
    }
    if !consumed.isEmpty {
        transaction.deleteMessages(consumed, forEachMedia: nil)
        let stillMissing = Set(remaining)
        var published = transaction.retrieveItemCacheEntry(id: ayuGhostPublishedKey())?.get(AyuGhostPublished.self) ?? AyuGhostPublished(ids: [])
        published.ids.append(contentsOf: publishedIds.filter { !stillMissing.contains($0) })
        if let entry = CodableEntry(published) {
            transaction.putItemCacheEntry(id: ayuGhostPublishedKey(), entry: entry)
        }
        let _ = ayuGhostPublishedFlag.swap(true)
    }
    if changed {
        ayuGhostStoreMirrors(transaction, list)
    }
    return remaining
}

/// The newest published message per chat, taken out of the store.
func ayuTakeGhostPublishedMessageIds(transaction: Transaction) -> [MessageId] {
    guard let published = transaction.retrieveItemCacheEntry(id: ayuGhostPublishedKey())?.get(AyuGhostPublished.self), !published.ids.isEmpty else {
        return []
    }
    transaction.removeItemCacheEntry(id: ayuGhostPublishedKey())
    var newest: [PeerId: MessageId] = [:]
    for id in published.ids where (newest[id.peerId]?.id ?? 0) < id.id {
        newest[id.peerId] = id
    }
    return Array(newest.values)
}

/// Deleting a stand-in also deletes the scheduled message it stands for.
func ayuGhostMirrorDeletion(transaction: Transaction, ids: [MessageId]) -> [MessageId] {
    let mirrors = ids.filter { $0.namespace == Namespaces.Message.Local }
    guard !mirrors.isEmpty else {
        return ids
    }
    var list = ayuGhostLoadMirrors(transaction)
    guard !list.entries.isEmpty else {
        return ids
    }
    var result = ids
    var changed = false
    for id in mirrors {
        guard let index = list.entries.firstIndex(where: { ayuGhostMirrorMessageId($0) == id }) else {
            continue
        }
        let mirror = list.entries[index]
        list.entries.remove(at: index)
        changed = true
        var scheduledId: MessageId?
        for namespace in [Namespaces.Message.ScheduledLocal, Namespaces.Message.ScheduledCloud] where scheduledId == nil {
            transaction.withAllMessages(peerId: id.peerId, namespace: namespace, { message in
                if message.timestamp == mirror.scheduleTime, message.text == mirror.text, !result.contains(message.id) {
                    scheduledId = message.id
                    return false
                }
                return true
            })
        }
        if let scheduledId {
            result.append(scheduledId)
        }
    }
    if changed {
        ayuGhostStoreMirrors(transaction, list)
    }
    return result
}
