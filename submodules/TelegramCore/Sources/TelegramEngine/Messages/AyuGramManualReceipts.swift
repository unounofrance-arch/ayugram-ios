import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit
import SGSimpleSettings

// MARK: - What the user sees while receipts are hidden

/// A view-once photo shown without its lifetime attributes, so opening it does not start the
/// server-side timer. Only the transient display copy changes; the stored message keeps its
/// attributes and still expires or disappears when the server says so.
public func ayuPrivateMediaDisplayMessage(_ message: Message) -> Message? {
    guard AyuGramSettings.shared.snapshot.suppressRead,
          message.flags.contains(.Incoming),
          message.containsSecretMedia,
          message.id.peerId.namespace == Namespaces.Peer.CloudUser,
          message.id.namespace == Namespaces.Message.Cloud,
          message.media.contains(where: { $0 is TelegramMediaImage }) else {
        return nil
    }
    let kept = message.attributes.filter { attribute in
        !(attribute is AutoclearTimeoutMessageAttribute) && !(attribute is AutoremoveTimeoutMessageAttribute) && !(attribute is ConsumableContentMessageAttribute)
    }
    return message.withUpdatedAttributes(kept)
}

// MARK: - Reporting reads on purpose

/// Marks a chat read because the user asked for it, then reports the mentions and reactions
/// that were waiting for a message in that chat.
func _internal_ayuReportRead(account: Account, messageId: MessageId, threadId: Int64?) -> Signal<Bool, NoError> {
    return ayuReportRead(postbox: account.postbox, network: account.network, stateManager: account.stateManager, messageId: messageId, requestedThreadId: threadId, allowOutgoing: false)
    |> mapToSignal { reported -> Signal<Bool, NoError> in
        return (_internal_ayuFlushDeferredReads(postbox: account.postbox, network: account.network, stateManager: account.stateManager, peerId: messageId.peerId)
        |> mapToSignal { _ -> Signal<Bool, NoError> in .complete() })
        |> then(.single(reported))
    }
}

/// Acknowledges the chat a message was just sent to, when the "read on send" option is on.
func _internal_ayuReportReadAfterSending(postbox: Postbox, network: Network, stateManager: AccountStateManager, accountPeerId: PeerId, messageId: MessageId) -> Signal<Bool, NoError> {
    guard AyuGramSettings.shared.snapshot.suppressRead,
          messageId.namespace == Namespaces.Message.Cloud,
          messageId.peerId != accountPeerId else {
        return .single(false)
    }
    return ayuReportRead(postbox: postbox, network: network, stateManager: stateManager, messageId: messageId, requestedThreadId: nil, allowOutgoing: true)
}

/// Runs after an outgoing message is delivered. Telegram marks the sender online on any
/// activity, so with the online status hidden the account is put back offline; mentions and
/// reactions read here are reported once the user writes in that chat.
func _internal_ayuAfterSending(postbox: Postbox, network: Network, stateManager: AccountStateManager, accountPeerId: PeerId, messageId: MessageId) -> Signal<Bool, NoError> {
    let privacy = AyuGramSettings.shared.snapshot
    let extra = AyuGramSettings.shared.extra
    if privacy.suppressOnline && extra.offlineAfterSending {
        let _ = (network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        |> `catch` { _ -> Signal<Api.Bool, NoError> in .single(.boolFalse) }).startStandalone()
    }
    let flushDeferredReads: Signal<Bool, NoError> = (privacy.suppressRead && messageId.namespace == Namespaces.Message.Cloud
        ? _internal_ayuFlushDeferredReads(postbox: postbox, network: network, stateManager: stateManager, peerId: messageId.peerId)
        : .complete())
    |> mapToSignal { _ -> Signal<Bool, NoError> in .complete() }
    guard extra.readOnSend else {
        return flushDeferredReads |> then(.single(false))
    }
    return _internal_ayuReportReadAfterSending(postbox: postbox, network: network, stateManager: stateManager, accountPeerId: accountPeerId, messageId: messageId)
    |> mapToSignal { reported -> Signal<Bool, NoError> in
        flushDeferredReads |> then(.single(reported))
    }
}

// MARK: - Which thread a receipt belongs to

/// A reply carries a threadId even in an ordinary supergroup; only the open forum topic (or the
/// topic of a message just sent) may scope a receipt.
func ayuReceiptThreadId(requested: Int64?, message: Int64?, isForum: Bool, afterSending: Bool) -> Int64? {
    let candidate = requested ?? (isForum && afterSending ? message : nil)
    guard let candidate, candidate > 0 else {
        return nil
    }
    return candidate
}

func ayuApplyThreadReceipt(transaction: Transaction, index: MessageIndex, threadId: Int64) {
    guard var data = transaction.getMessageHistoryThreadInfo(peerId: index.id.peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self), index.id.id > data.maxIncomingReadId else {
        return
    }
    if let count = transaction.getThreadMessageCount(peerId: index.id.peerId, threadId: threadId, namespace: index.id.namespace, fromIdExclusive: data.maxIncomingReadId, toIndex: index) {
        data.incomingUnreadCount = max(0, data.incomingUnreadCount - Int32(count))
    }
    data.maxIncomingReadId = index.id.id
    data.maxKnownMessageId = max(data.maxKnownMessageId, index.id.id)
    data.isMarkedUnread = false
    if let entry = StoredMessageHistoryThreadInfo(data) {
        transaction.setMessageHistoryThreadInfo(peerId: index.id.peerId, threadId: threadId, info: entry)
    }
}

// MARK: - Mentions

/// A mention may be reported without the sender noticing, unless its read state is visible:
/// voice messages, round videos and anything with a timer.
func ayuMentionReadIsPrivate(media: [Media], attributes: [MessageAttribute]) -> Bool {
    if attributes.contains(where: { $0 is AutoremoveTimeoutMessageAttribute || $0 is AutoclearTimeoutMessageAttribute }) {
        return false
    }
    return !media.contains(where: { item in
        guard let file = item as? TelegramMediaFile else {
            return false
        }
        return file.isVoice || file.isInstantVideo
    })
}

/// Consumes a mention on this device only: no media timer starts and no content receipt is
/// sent. It also repairs mentions left pending by older builds.
func ayuConsumeMentionLocally(transaction: Transaction, id: MessageId) {
    transaction.updateMessage(id, update: { message in
        var attributes = message.attributes
        for index in attributes.indices {
            if attributes[index] is ConsumablePersonalMentionMessageAttribute {
                attributes[index] = ConsumablePersonalMentionMessageAttribute(consumed: true, pending: false)
            }
        }
        return .update(StoreMessage(id: message.id, customStableId: nil, globallyUniqueId: message.globallyUniqueId, groupingKey: message.groupingKey, threadId: message.threadId, timestamp: message.timestamp, flags: StoreMessageFlags(message.flags), tags: message.tags, globalTags: message.globalTags, localTags: message.localTags, forwardInfo: message.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: message.author?.id, text: message.text, attributes: attributes, media: message.media))
    })
    transaction.setPendingMessageAction(type: .consumeUnseenPersonalMessage, id: id, action: nil)
}

// MARK: - The request itself

private func ayuReportRead(postbox: Postbox, network: Network, stateManager: AccountStateManager, messageId: MessageId, requestedThreadId: Int64?, allowOutgoing: Bool) -> Signal<Bool, NoError> {
    guard messageId.namespace == Namespaces.Message.Cloud else {
        return .single(false)
    }
    return postbox.transaction { transaction -> (Peer?, Message?) in
        (transaction.getPeer(messageId.peerId), transaction.getMessage(messageId))
    }
    |> mapToSignal { peer, message -> Signal<Bool, NoError> in
        guard let peer, let message, message.flags.contains(.Incoming) || allowOutgoing else {
            return .single(false)
        }
        let threadId = ayuReceiptThreadId(requested: requestedThreadId, message: message.threadId, isForum: peer.isForumOrMonoForum, afterSending: allowOutgoing)
        let request: Signal<Bool, MTRpcError>
        if let threadId, let inputPeer = apiInputPeer(peer) {
            if peer.isMonoForum {
                request = postbox.transaction { transaction -> Api.InputPeer? in
                    transaction.getPeer(PeerId(threadId)).flatMap(apiInputPeer)
                }
                |> castError(MTRpcError.self)
                |> mapToSignal { subPeer -> Signal<Bool, MTRpcError> in
                    guard let subPeer else {
                        return .single(false)
                    }
                    return network.request(Api.functions.messages.readSavedHistory(parentPeer: inputPeer, peer: subPeer, maxId: messageId.id))
                    |> map { result in
                        if case .boolTrue = result { return true }
                        return false
                    }
                }
            } else {
                request = network.request(Api.functions.messages.readDiscussion(peer: inputPeer, msgId: Int32(clamping: threadId), readMaxId: messageId.id))
                |> map { result in
                    if case .boolTrue = result { return true }
                    return false
                }
            }
        } else if let channel = peer as? TelegramChannel, let inputChannel = apiInputChannel(channel) {
            request = network.request(Api.functions.channels.readHistory(channel: inputChannel, maxId: messageId.id))
            |> map { result in
                if case .boolTrue = result { return true }
                return false
            }
        } else if let inputPeer = apiInputPeer(peer) {
            request = network.request(Api.functions.messages.readHistory(peer: inputPeer, maxId: messageId.id))
            |> map { result -> Bool in
                if case let .affectedMessages(affected) = result {
                    stateManager.addUpdateGroups([.updatePts(pts: affected.pts, ptsCount: affected.ptsCount)])
                }
                return true
            }
        } else {
            return .single(false)
        }
        return request
        |> `catch` { _ in .single(false) }
        |> mapToSignal { reported -> Signal<Bool, NoError> in
            guard reported else {
                return .single(false)
            }
            return postbox.transaction { transaction -> Bool in
                if let threadId {
                    ayuApplyThreadReceipt(transaction: transaction, index: message.index, threadId: threadId)
                } else {
                    let _ = transaction.applyInteractiveReadMaxIndex(message.index, synchronize: false)
                }
                let mentions = transaction.getMessageCounterMembers(MessageCounterKey(peerId: messageId.peerId, threadId: threadId, kind: .mention), from: Int32.min, limit: 0).map { MessageIndex(id: MessageId(peerId: messageId.peerId, namespace: messageId.namespace, id: $0), timestamp: 0) }
                for index in mentions where index.id.id <= messageId.id {
                    ayuConsumeMentionLocally(transaction: transaction, id: index.id)
                    ayuDeferMentionRead(transaction: transaction, id: index.id)
                }
                return true
            }
        }
    }
}

/// Marks a view-once message as viewed on the server because the user chose to view it, and
/// consumes it locally without sending a content receipt.
func _internal_ayuReportContentViewed(account: Account, messageId: MessageId) -> Signal<Bool, NoError> {
    guard messageId.namespace == Namespaces.Message.Cloud,
          messageId.peerId.namespace == Namespaces.Peer.CloudUser else {
        return .single(false)
    }
    return account.postbox.transaction { transaction -> Bool in
        guard let message = transaction.getMessage(messageId), message.flags.contains(.Incoming) else {
            return false
        }
        return message.containsSecretMedia && message.media.contains(where: { media in
            if media is TelegramMediaImage {
                return true
            }
            if let file = media as? TelegramMediaFile {
                return file.isVideo || file.isInstantVideo || file.isVoice
            }
            return false
        })
    }
    |> mapToSignal { available -> Signal<Bool, NoError> in
        guard available else {
            return .single(false)
        }
        return account.network.request(Api.functions.messages.readMessageContents(id: [messageId.id]))
        |> map { result -> Bool in
            if case let .affectedMessages(affected) = result {
                account.stateManager.addUpdateGroups([.updatePts(pts: affected.pts, ptsCount: affected.ptsCount)])
            }
            return true
        }
        |> `catch` { _ in .single(false) }
        |> mapToSignal { reported -> Signal<Bool, NoError> in
            guard reported else {
                return .single(false)
            }
            return _internal_markMessageContentAsConsumedInteractively(postbox: account.postbox, messageId: messageId, reportToServer: false, allowPrivateConsumption: true)
            |> map { true }
        }
    }
}
