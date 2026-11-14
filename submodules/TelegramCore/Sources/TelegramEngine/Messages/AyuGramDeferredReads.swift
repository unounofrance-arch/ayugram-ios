import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit
import SGSimpleSettings

/// One message whose reactions this device has already seen, with the reaction keys that were
/// visible at that moment. A later sync that brings new reactions to the same message must not
/// be hidden by this record, which is why the keys are kept.
private struct AyuSeenReactions: Codable {
    var messageId: Int32
    var keys: [String]
}

/// What Ghost Mode keeps on this device instead of reporting to the server: the mentions and
/// reactions read here. Both lists are bounded; the oldest entries fall off.
private struct AyuDeferredReadsState: Codable {
    var mentions: [Int32] = []
    var reactions: [Int32] = []
    var seen: [AyuSeenReactions]?
}

private let ayuDeferredReadsCapacity = 500
private let ayuDeferredReadsFlushLimit = 100
private let ayuDeferredReadsCollection: ItemCacheCollectionId = 121

private func ayuDeferredReadsKey(_ peerId: PeerId) -> ItemCacheEntryId {
    let key = ValueBoxKey(length: 8)
    key.setInt64(0, value: peerId.toInt64())
    return ItemCacheEntryId(collectionId: ayuDeferredReadsCollection, key: key)
}

private func ayuLoadDeferredReads(_ transaction: Transaction, _ peerId: PeerId) -> AyuDeferredReadsState {
    return transaction.retrieveItemCacheEntry(id: ayuDeferredReadsKey(peerId))?.get(AyuDeferredReadsState.self) ?? AyuDeferredReadsState()
}

/// Applies `change` and writes the record back, keeping both lists inside their bound and
/// dropping the seen-reaction records of messages that are no longer deferred.
private func ayuUpdateDeferredReads(_ transaction: Transaction, _ peerId: PeerId, _ change: (inout AyuDeferredReadsState) -> Void) {
    var state = ayuLoadDeferredReads(transaction, peerId)
    change(&state)
    if state.mentions.count > ayuDeferredReadsCapacity {
        state.mentions = Array(state.mentions.suffix(ayuDeferredReadsCapacity))
    }
    if state.reactions.count > ayuDeferredReadsCapacity {
        state.reactions = Array(state.reactions.suffix(ayuDeferredReadsCapacity))
    }
    let deferred = Set(state.reactions)
    if let seen = state.seen {
        let kept = seen.filter { deferred.contains($0.messageId) }
        state.seen = kept.isEmpty ? nil : kept
    }
    if state.mentions.isEmpty && state.reactions.isEmpty {
        transaction.removeItemCacheEntry(id: ayuDeferredReadsKey(peerId))
    } else if let entry = CodableEntry(state) {
        transaction.putItemCacheEntry(id: ayuDeferredReadsKey(peerId), entry: entry)
    }
}

// MARK: - Recording

func ayuDeferMentionRead(transaction: Transaction, id: MessageId) {
    guard id.namespace == Namespaces.Message.Cloud else {
        return
    }
    ayuUpdateDeferredReads(transaction, id.peerId) { state in
        if !state.mentions.contains(id.id) {
            state.mentions.append(id.id)
        }
    }
}

/// The reaction keys of a message, formatted so two syncs can be compared: `b` for a built-in
/// emoji, `c` for a custom one, `s` for a star reaction.
private func ayuReactionKeys(_ transaction: Transaction, _ id: MessageId, unseen: Bool) -> [String] {
    guard let reactions = transaction.getMessage(id)?.attributes.first(where: { $0 is ReactionsMessageAttribute }) as? ReactionsMessageAttribute else {
        return []
    }
    return reactions.recentPeers.filter { $0.isUnseen == unseen }.map { peer in
        let value: String
        switch peer.value {
        case let .builtin(emoji):
            value = "b" + emoji
        case let .custom(fileId):
            value = "c\(fileId)"
        case .stars:
            value = "s"
        }
        return "\(peer.peerId.toInt64()):\(value):\(peer.timestamp ?? 0)"
    }
}

func ayuDeferReactionRead(transaction: Transaction, id: MessageId) {
    guard id.namespace == Namespaces.Message.Cloud else {
        return
    }
    let keys = ayuReactionKeys(transaction, id, unseen: false)
    ayuUpdateDeferredReads(transaction, id.peerId) { state in
        if !state.reactions.contains(id.id) {
            state.reactions.append(id.id)
        }
        var seen = state.seen ?? []
        let previous = seen.first(where: { $0.messageId == id.id })?.keys ?? []
        seen.removeAll { $0.messageId == id.id }
        seen.append(AyuSeenReactions(messageId: id.id, keys: Array(Set(previous + keys)).sorted()))
        state.seen = seen
    }
}

// MARK: - Queries

func ayuIsDeferredMentionRead(transaction: Transaction, id: MessageId) -> Bool {
    return ayuLoadDeferredReads(transaction, id.peerId).mentions.contains(id.id)
}

/// True when every reaction still unseen on this message was already seen here, so a sync must
/// not bring it back as new.
func ayuIsDeferredReactionRead(transaction: Transaction, id: MessageId) -> Bool {
    let state = ayuLoadDeferredReads(transaction, id.peerId)
    guard state.reactions.contains(id.id), let seen = state.seen?.first(where: { $0.messageId == id.id }) else {
        return false
    }
    return Set(ayuReactionKeys(transaction, id, unseen: true)).isSubset(of: Set(seen.keys))
}

/// Marks reactions and poll votes read on this device only.
func ayuMarkReactionsSeenLocally(transaction: Transaction, id: MessageId) {
    transaction.updateMessage(id, update: { message in
        var attributes = message.attributes
        for index in attributes.indices {
            if let reactions = attributes[index] as? ReactionsMessageAttribute, reactions.hasUnseen {
                attributes[index] = reactions.withAllSeen()
            }
        }
        var media = message.media
        for index in media.indices {
            if let poll = media[index] as? TelegramMediaPoll {
                media[index] = poll.withoutUnreadResults()
            }
        }
        var tags = message.tags
        tags.remove(.unseenReaction)
        tags.remove(.unseenPollVote)
        return .update(StoreMessage(id: message.id, customStableId: nil, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: StoreMessageFlags(message.flags), tags: tags, globalTags: message.globalTags, localTags: message.localTags, forwardInfo: message.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: attributes, media: media))
    })
}

// MARK: - Reporting

/// Reports the mentions and reactions read here in a chat the user has just written to.
/// Mentions whose read state the sender can see (voice, round video, timer media) are never
/// reported; the rest goes in one request, at most `ayuDeferredReadsFlushLimit` ids at a time.
func _internal_ayuFlushDeferredReads(postbox: Postbox, network: Network, stateManager: AccountStateManager, peerId: PeerId) -> Signal<Void, NoError> {
    let payload: Signal<(Peer?, [Int32]), NoError> = postbox.transaction { transaction -> (Peer?, [Int32]) in
        let state = ayuLoadDeferredReads(transaction, peerId)
        let privateMentions = state.mentions.filter { id in
            guard let message = transaction.getMessage(MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: id)) else {
                return false
            }
            return ayuMentionReadIsPrivate(media: message.media, attributes: message.attributes)
        }
        let ids = Array(Set(privateMentions + state.reactions).sorted().suffix(ayuDeferredReadsFlushLimit))
        return (transaction.getPeer(peerId), ids)
    }
    return payload
    |> mapToSignal { peer, ids -> Signal<Void, NoError> in
        guard let peer, !ids.isEmpty else {
            return .complete()
        }
        let request: Signal<Bool, NoError>
        if peerId.namespace == Namespaces.Peer.CloudChannel {
            guard let channel = apiInputChannel(peer) else {
                return .complete()
            }
            request = network.request(Api.functions.channels.readMessageContents(channel: channel, id: ids))
            |> map { _ in true }
            |> `catch` { _ in .single(false) }
        } else if peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.CloudGroup {
            request = network.request(Api.functions.messages.readMessageContents(id: ids))
            |> map { result -> Bool in
                if case let .affectedMessages(affected) = result {
                    stateManager.addUpdateGroups([.updatePts(pts: affected.pts, ptsCount: affected.ptsCount)])
                }
                return true
            }
            |> `catch` { _ in .single(false) }
        } else {
            return .complete()
        }
        return request
        |> mapToSignal { reported -> Signal<Void, NoError> in
            guard reported else {
                return .complete()
            }
            return postbox.transaction { transaction -> Void in
                let sent = Set(ids)
                ayuUpdateDeferredReads(transaction, peerId) { state in
                    state.mentions.removeAll { sent.contains($0) }
                    state.reactions.removeAll { sent.contains($0) }
                }
            }
        }
    }
}
