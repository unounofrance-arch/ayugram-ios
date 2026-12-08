import Foundation
import Postbox
import SGSimpleSettings

/// Writes what happened to a remote deletion into the session log. Counts only: the log is
/// meant to be shareable, so no chat or message identifiers go in.
func ayuGramLogDeletion(transaction: Transaction, source: String, ids: [MessageId], unresolved: Int = 0) {
    var parts: [String] = []
    if !ids.isEmpty {
        parts.append("\(ids.count) ids")
    }
    if unresolved > 0 {
        parts.append("\(unresolved) not found in any chat")
    }
    if !parts.isEmpty {
        AyuGramSessionLog.log("delete \(source): " + parts.joined(separator: ", "))
    }
}

/// Turns messages the server has just deleted into local copies: the text and media stay in the
/// chat behind an `AyuHistoryMessageAttribute` marker, flagged so the UI can dim them.
func ayuGramDeleteRemoteMessages(transaction: Transaction, mediaBox: MediaBox, ids: [MessageId], manualAddMessageThreadStatsDifference: ((MessageThreadKey, Int, Int) -> Void)? = nil) {
    let ids = ids.filter { transaction.getMessage($0)?.ayuHistory?.deletedAt == nil }
    guard !ids.isEmpty else {
        return
    }
    let recorded = ayuGramRecordHistory(transaction: transaction, mediaBox: mediaBox, ids: ids, event: "deleted")
    let keepAll = AyuGramSettings.shared.snapshot.messageHistory
    var retained: [StoreMessage] = []
    for id in ids where recorded.contains(id) || (keepAll && ayuGramIsRetainable(transaction: transaction, id: id)) {
        guard let message = transaction.getMessage(id) else {
            continue
        }
        // A kept copy of a one-time or timer message must not expire again.
        var attributes = message.attributes.filter { !($0 is AyuHistoryMessageAttribute || $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute) }
        attributes.append(AyuHistoryMessageAttribute(originalText: message.ayuHistory?.originalText ?? message.text, editedAt: message.ayuHistory?.editedAt, deletedAt: message.ayuHistory?.deletedAt ?? Int32(Date().timeIntervalSince1970)))
        var flags = StoreMessageFlags(message.flags)
        flags.insert(.AyuLocallyDeleted)
        flags.remove(.TopIndexable)
        flags.remove(.ReactionsArePossible)
        retained.append(StoreMessage(id: .Id(id), customStableId: message.stableId, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: flags, tags: [], globalTags: [], localTags: [], forwardInfo: message.forwardInfo.map(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: attributes, media: ayuGramKeptMedia(mediaBox: mediaBox, media: ayuGramRetainedMedia(transaction: transaction, mediaBox: mediaBox, message: message))))
    }
    _internal_deleteMessages(transaction: transaction, mediaBox: mediaBox, ids: ids, manualAddMessageThreadStatsDifference: manualAddMessageThreadStatsDifference)
    let _ = transaction.addMessages(retained, location: .Random)
    ayuGramNoteKeptPeers(transaction: transaction, peerIds: Set(retained.compactMap { message -> PeerId? in
        if case let .Id(id) = message.id {
            return id.peerId
        }
        return nil
    }))
    ayuGramFlagDeletedChats(transaction: transaction, retained: retained.compactMap { message -> MessageId? in
        if case let .Id(id) = message.id {
            return id
        }
        return nil
    })
}

/// Keeps the version of a message before an edit. Reactions, view counters and refreshed file
/// references also arrive as edits, so only a changed text or replaced media counts.
func ayuGramRecordEdit(transaction: Transaction, mediaBox: MediaBox, id: MessageId, updated: StoreMessage) -> AyuHistoryMessageAttribute? {
    guard let previous = transaction.getMessage(id), previous.ayuHistory?.deletedAt == nil else {
        return nil
    }
    let textChanged = previous.text != updated.text
    let mediaChanged = ayuGramEditableMediaIds(previous.media) != ayuGramEditableMediaIds(updated.media)
    guard textChanged || mediaChanged else {
        return previous.ayuHistory
    }
    if ayuGramRecordHistory(transaction: transaction, mediaBox: mediaBox, ids: [id], event: "edited").contains(id) {
        ayuGramCompleteEditSnapshot(transaction: transaction, id: id, updatedText: updated.text)
    } else if !(AyuGramSettings.shared.snapshot.messageHistory && ayuGramIsHistoryCandidate(transaction: transaction, id: id)) {
        return previous.ayuHistory
    }
    // Chats outside Message history keep the first version on the message itself, so the
    // "before edit" text can still be shown.
    return AyuHistoryMessageAttribute(originalText: previous.ayuHistory?.originalText ?? previous.text, editedAt: Int32(Date().timeIntervalSince1970), deletedAt: nil)
}

private func ayuGramEditableMediaIds(_ media: [Media]) -> [MediaId] {
    media.filter { !($0 is TelegramMediaWebpage) }.compactMap { $0.id }
}

/// Drops the local "edited" marker from messages whose history record is gone.
func ayuGramClearLocalEditMarker(transaction: Transaction, ids: Set<MessageId>) {
    for id in ids {
        guard let message = transaction.getMessage(id), let marker = message.ayuHistory, marker.deletedAt == nil else {
            continue
        }
        let attributes = message.attributes.filter { !($0 is AyuHistoryMessageAttribute) } + [AyuHistoryMessageAttribute(originalText: "", editedAt: nil, deletedAt: nil)]
        transaction.updateMessage(id) { _ in
            return .update(StoreMessage(id: .Id(id), customStableId: nil, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: StoreMessageFlags(message.flags), tags: message.tags, globalTags: message.globalTags, localTags: message.localTags, forwardInfo: message.forwardInfo.map(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: attributes, media: message.media))
        }
    }
}
