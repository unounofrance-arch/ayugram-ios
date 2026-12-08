import Foundation
import Postbox

/// Marks a message AyuGram kept after the server deleted it, or whose text it saved before an
/// edit. The attribute survives a server refresh, so a synced copy does not lose the record.
public final class AyuHistoryMessageAttribute: MessageAttribute {
    public var retainedOnServerRefresh: Bool { true }

    public let originalText: String
    public let editedAt: Int32?
    public let deletedAt: Int32?

    public init(originalText: String, editedAt: Int32?, deletedAt: Int32?) {
        self.originalText = originalText
        self.editedAt = editedAt
        self.deletedAt = deletedAt
    }

    /// A message that reappears on the server is no longer a deleted one; its edited version,
    /// if any, is kept.
    public func ayuRestoredOnServerRefresh() -> MessageAttribute {
        guard deletedAt != nil else {
            return self
        }
        return AyuHistoryMessageAttribute(originalText: editedAt == nil ? "" : originalText, editedAt: editedAt, deletedAt: nil)
    }

    public init(decoder: PostboxDecoder) {
        self.originalText = decoder.decodeStringForKey("t", orElse: "")
        self.editedAt = decoder.decodeOptionalInt32ForKey("e")
        self.deletedAt = decoder.decodeOptionalInt32ForKey("d")
    }

    public func encode(_ encoder: PostboxEncoder) {
        encoder.encodeString(originalText, forKey: "t")
        if let editedAt {
            encoder.encodeInt32(editedAt, forKey: "e")
        } else {
            encoder.encodeNil(forKey: "e")
        }
        if let deletedAt {
            encoder.encodeInt32(deletedAt, forKey: "d")
        } else {
            encoder.encodeNil(forKey: "d")
        }
    }
}

public extension Message {
    /// The record of a message that was deleted or edited, nil for every other message.
    var ayuHistory: AyuHistoryMessageAttribute? {
        guard let marker = attributes.first(where: { $0 is AyuHistoryMessageAttribute }) as? AyuHistoryMessageAttribute,
              marker.editedAt != nil || marker.deletedAt != nil else {
            return nil
        }
        return marker
    }
}
