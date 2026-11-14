import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// Screenshots and screen recordings of disappearing media and secret chats are not reported to
/// the other side. On by design: the client is meant to leave no trace.
public func ayuGramSuppressesScreenshotNotices() -> Bool {
    return true
}

/// Whether the local "unlock restricted content" option is on. Off by default: the other side
/// asked for the restriction.
public func ayuGramIgnoresCopyProtection() -> Bool {
    AyuGramSettings.shared.extra.ignoreCopyProtection
}

/// Whether the server refuses to forward a message from its chat, independent of the local
/// option. Forwarding such a message has to be done by re-uploading it as a new one.
private func ayuIsSourceCopyProtected(transaction: Transaction, message: Message) -> Bool {
    if message.flags.contains(.CopyProtected) {
        return true
    }
    if let group = transaction.getPeer(message.id.peerId) as? TelegramGroup, group.flags.contains(.copyProtectionEnabled) {
        return true
    }
    if let channel = transaction.getPeer(message.id.peerId) as? TelegramChannel, channel.flags.contains(.copyProtectionEnabled) {
        return true
    }
    if let cached = transaction.getPeerCachedData(peerId: message.id.peerId) as? CachedUserData, cached.flags.contains(.copyProtectionEnabled) || cached.flags.contains(.myCopyProtectionEnabled) {
        return true
    }
    return false
}

/// Replaces forwards that the server would refuse with copies sent as new messages: text and
/// entities are kept, media is downloaded and uploaded again. A message AyuGram kept after it
/// was deleted exists only on this device, so it always goes this way.
func ayuPrepareProtectedForwards(account: Account, peerId: PeerId, messages: [(Bool, EnqueueMessage)]) -> Signal<[(Bool, EnqueueMessage)], NoError> {
    guard peerId.namespace != Namespaces.Peer.SecretChat else {
        return .single(messages)
    }
    let ignoresProtection = ayuGramIgnoresCopyProtection()
    guard messages.contains(where: { _, message in
        if case .forward = message { return true }
        return false
    }) else {
        return .single(messages)
    }
    let sources: Signal<[Int: Message], NoError> = account.postbox.transaction { transaction -> [Int: Message] in
        var result: [Int: Message] = [:]
        for index in messages.indices {
            guard case let .forward(sourceId, _, _, _, _) = messages[index].1,
                  sourceId.namespace == Namespaces.Message.Cloud || sourceId.peerId.namespace == Namespaces.Peer.SecretChat,
                  let source = transaction.getMessage(sourceId) else {
                continue
            }
            // Secret chat messages live only here, kept deletions only here, and protected
            // sources only when the option allows it.
            if sourceId.peerId.namespace == Namespaces.Peer.SecretChat
                || source.flags.contains(.AyuLocallyDeleted)
                || (ignoresProtection && ayuIsSourceCopyProtected(transaction: transaction, message: source)) {
                result[index] = source
            }
        }
        return result
    }
    return sources
    |> mapToSignal { copies -> Signal<[(Bool, EnqueueMessage)], NoError> in
        guard !copies.isEmpty else {
            return .single(messages)
        }
        var groupingKeys: [Int64: Int64] = [:]
        let signals: [Signal<(Bool, EnqueueMessage), NoError>] = messages.enumerated().map { index, original in
            guard let source = copies[index], case let .forward(_, threadId, grouping, attributes, correlationId) = original.1 else {
                return .single(original)
            }
            var localGroupingKey: Int64?
            if case .auto = grouping, let sourceKey = source.groupingKey {
                if let existing = groupingKeys[sourceKey] {
                    localGroupingKey = existing
                } else {
                    let value = Int64.random(in: 1 ... Int64.max)
                    groupingKeys[sourceKey] = value
                    localGroupingKey = value
                }
            }
            return ayuCopyAsNewMessage(account: account, peerId: peerId, source: source, threadId: threadId, attributes: attributes, correlationId: correlationId, localGroupingKey: localGroupingKey)
            |> map { copy in copy ?? original }
        }
        return combineLatest(signals)
    }
}

/// Builds the replacement message: same text, same entities, media copied into a new local file
/// so the pending-message manager uploads it as an ordinary attachment.
private func ayuCopyAsNewMessage(account: Account, peerId: PeerId, source: Message, threadId: Int64?, attributes: [MessageAttribute], correlationId: Int64?, localGroupingKey: Int64?) -> Signal<(Bool, EnqueueMessage)?, NoError> {
    var hideCaptions = false
    var outgoing: [MessageAttribute] = []
    for attribute in attributes {
        if let options = attribute as? ForwardOptionsMessageAttribute {
            hideCaptions = options.hideCaptions
        } else {
            outgoing.append(attribute)
        }
    }
    let media = source.media.first(where: { !($0 is TelegramMediaWebpage) })
    let mediaCarriesCaption = media.flatMap { $0 is TelegramMediaImage || $0 is TelegramMediaFile } ?? false
    let text = hideCaptions && mediaCarriesCaption ? "" : source.text
    if !text.isEmpty, let entities = source.textEntitiesAttribute?.entities, !entities.isEmpty {
        outgoing.append(TextEntitiesMessageAttribute(entities: entities))
    }
    let replyTo = threadId.flatMap { EngineMessageReplySubject(messageId: MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: Int32(clamping: $0)), quote: nil, innerSubject: nil) }
    func message(_ reference: AnyMediaReference?) -> (Bool, EnqueueMessage) {
        (true, .message(text: text, attributes: outgoing, inlineStickers: [:], mediaReference: reference, threadId: threadId, replyToMessageId: replyTo, replyToStoryId: nil, localGroupingKey: localGroupingKey, correlationId: correlationId, bubbleUpEmojiOrStickersets: []))
    }
    // Media of a deleted message may already be gone from the server; the text still goes.
    let textOnly: (Bool, EnqueueMessage)? = source.flags.contains(.AyuLocallyDeleted) && !text.isEmpty ? message(nil) : nil

    guard let media else {
        return .single(text.isEmpty ? nil : message(nil))
    }
    if let image = media as? TelegramMediaImage, let largest = largestImageRepresentation(image.representations) {
        return ayuCopyResource(account: account, source: source, media: image, resource: largest.resource, size: nil)
        |> map { resource -> (Bool, EnqueueMessage)? in
            guard let resource else {
                return textOnly
            }
            let copy = TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: Int64.random(in: Int64.min ... Int64.max)), representations: [TelegramMediaImageRepresentation(dimensions: largest.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: nil)], immediateThumbnailData: image.immediateThumbnailData, reference: nil, partialReference: nil, flags: [])
            return message(.standalone(media: copy))
        }
    }
    if let file = media as? TelegramMediaFile {
        // Sticker packs are public documents and stay reusable.
        if file.isSticker || file.isAnimatedSticker || file.isVideoSticker || file.isCustomEmoji {
            return .single(message(.standalone(media: file)))
        }
        return ayuCopyResource(account: account, source: source, media: file, resource: file.resource, size: file.size)
        |> map { resource -> (Bool, EnqueueMessage)? in
            guard let resource else {
                return textOnly
            }
            let copy = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: Int64.random(in: Int64.min ... Int64.max)), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: file.immediateThumbnailData, mimeType: file.mimeType, size: file.size, attributes: file.attributes, alternativeRepresentations: [])
            return message(.standalone(media: copy))
        }
    }
    if media is TelegramMediaContact {
        return .single(message(.standalone(media: media)))
    }
    if let map = media as? TelegramMediaMap, map.liveBroadcastingTimeout == nil {
        return .single(message(.standalone(media: map)))
    }
    return .single(nil)
}

/// Makes a private copy of the source resource inside the media box. A kept deleted message
/// already points at such a copy, which is reused as is.
private func ayuCopyResource(account: Account, source: Message, media: Media, resource: MediaResource, size: Int64?) -> Signal<TelegramMediaResource?, NoError> {
    if let local = resource as? LocalFileReferenceMediaResource {
        guard FileManager.default.fileExists(atPath: local.localFilePath) else {
            return .single(nil)
        }
        return .single(LocalFileReferenceMediaResource(localFilePath: local.localFilePath, randomId: Int64.random(in: Int64.min ... Int64.max), size: local.size))
    }
    let mediaBox = account.postbox.mediaBox
    let fetch = fetchedMediaResource(mediaBox: mediaBox, userLocation: .peer(source.id.peerId), userContentType: .other, reference: .media(media: .message(message: MessageReference(source), media: media), resource: resource))
    let ready = mediaBox.resourceData(resource)
    |> filter { $0.complete }
    |> take(1)
    return Signal { subscriber in
        let fetchDisposable = fetch.start(error: { _ in
            subscriber.putNext(nil)
            subscriber.putCompletion()
        })
        let readyDisposable = ready.start(next: { _ in
            let copy = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max), size: size)
            mediaBox.copyResourceData(from: resource.id, to: copy.id, synchronous: true)
            subscriber.putNext(copy as TelegramMediaResource)
            subscriber.putCompletion()
        })
        return ActionDisposable {
            fetchDisposable.dispose()
            readyDisposable.dispose()
        }
    }
}
