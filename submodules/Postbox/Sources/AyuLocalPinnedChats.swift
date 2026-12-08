import Foundation

/// Locally pinned chats, stored as a preferences entry. The container has to be keyed: the
/// Postbox Codable adapter expects a dictionary at the top level.
struct AyuLocalPinnedChats: Codable {
    var ids: [Int64]
}
