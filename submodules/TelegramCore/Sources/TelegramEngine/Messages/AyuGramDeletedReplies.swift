import Foundation
import Postbox
import SwiftSignalKit

/// A quote of a deleted message is trimmed to this many characters.
private let ayuDeletedReplyQuoteLimit = 200

/// A short stand-in for a message that has no text, so a quote is never empty.
private func ayuDeletedReplyLabel(_ message: Message) -> String {
    for media in message.media {
        if media is TelegramMediaImage {
            return "🖼"
        }
        if let file = media as? TelegramMediaFile {
            if file.isSticker || file.isAnimatedSticker || file.isVideoSticker {
                for attribute in file.attributes {
                    if case let .Sticker(displayText, _, _) = attribute, !displayText.isEmpty {
                        return displayText
                    }
                }
                return "🏷"
            }
            if file.isVoice {
                return "🎤"
            }
            if file.isInstantVideo || file.isVideo {
                return "📹"
            }
            if file.isMusic {
                return "🎵"
            }
            return "📎"
        }
        if media is TelegramMediaMap {
            return "📍"
        }
        if media is TelegramMediaContact {
            return "👤"
        }
        if media is TelegramMediaPoll {
            return "📊"
        }
    }
    return "💬"
}

/// A reply to a message the server no longer has cannot be sent as a reply: Telegram would drop
/// the quote. The reply becomes a normal message with the quoted text at the top, formatted as a
/// block quote with the author mentioned, so the conversation still reads correctly.
func ayuPrepareDeletedReplies(account: Account, messages: [(Bool, EnqueueMessage)]) -> Signal<[(Bool, EnqueueMessage)], NoError> {
    let repliesToCloud = messages.contains { _, message in
        guard case let .message(_, _, _, _, _, replyTo, _, _, _, _) = message, let replyTo else {
            return false
        }
        return replyTo.messageId.namespace == Namespaces.Message.Cloud
    }
    guard repliesToCloud else {
        return .single(messages)
    }
    return account.postbox.transaction { transaction -> [(Bool, EnqueueMessage)] in
        messages.map { transformed, message -> (Bool, EnqueueMessage) in
            guard case let .message(text, attributes, inlineStickers, mediaReference, threadId, replyTo, replyToStoryId, localGroupingKey, correlationId, bubbleUpEmojiOrStickersets) = message,
                  let replyTo,
                  let source = transaction.getMessage(replyTo.messageId),
                  source.flags.contains(.AyuLocallyDeleted) else {
                return (transformed, message)
            }
            let author = source.author ?? transaction.getPeer(source.id.peerId)
            let name = author?.debugDisplayTitle ?? ""
            var quote = replyTo.quote?.text ?? source.text
            quote = quote.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if quote.isEmpty {
                quote = ayuDeletedReplyLabel(source)
            } else if quote.count > ayuDeletedReplyQuoteLimit {
                quote = String(quote.prefix(ayuDeletedReplyQuoteLimit)) + "…"
            }
            let header = name.isEmpty ? quote : name + ": " + quote
            let headerLength = (header as NSString).length
            let nameLength = (name as NSString).length

            var entities: [MessageTextEntity] = [MessageTextEntity(range: 0 ..< headerLength, type: .BlockQuote(isCollapsed: false))]
            if nameLength > 0, let author {
                if author is TelegramUser {
                    entities.append(MessageTextEntity(range: 0 ..< nameLength, type: .TextMention(peerId: author.id)))
                } else {
                    entities.append(MessageTextEntity(range: 0 ..< nameLength, type: .Bold))
                }
            }
            // The entities of the reply itself move down by the quoted header.
            let offset = headerLength + 1
            for entity in attributes.compactMap({ $0 as? TextEntitiesMessageAttribute }).first?.entities ?? [] {
                entities.append(MessageTextEntity(range: (entity.range.lowerBound + offset) ..< (entity.range.upperBound + offset), type: entity.type))
            }
            var updatedAttributes = attributes.filter { !($0 is TextEntitiesMessageAttribute) }
            updatedAttributes.append(TextEntitiesMessageAttribute(entities: entities))
            let updatedText = text.isEmpty ? header : header + "\n" + text
            return (transformed, .message(text: updatedText, attributes: updatedAttributes, inlineStickers: inlineStickers, mediaReference: mediaReference, threadId: threadId, replyToMessageId: nil, replyToStoryId: replyToStoryId, localGroupingKey: localGroupingKey, correlationId: correlationId, bubbleUpEmojiOrStickersets: bubbleUpEmojiOrStickersets))
        }
    }
}
