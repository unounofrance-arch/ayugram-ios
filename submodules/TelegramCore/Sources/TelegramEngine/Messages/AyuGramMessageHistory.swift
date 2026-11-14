import Foundation
import Postbox
import SwiftSignalKit
import SGSimpleSettings

/// Which chats are archived and whether media is copied along with the text.
public struct AyuGramHistoryPolicy: Codable, Equatable {
    public var selectedChats: [Int64] = []
    /// Copies the media of a kept message next to its text. A real switch: when off only the
    /// text is archived.
    public var savePhotos: Bool = true
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case selectedChats
        case savePhotos
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.selectedChats = try container.decodeIfPresent([Int64].self, forKey: .selectedChats) ?? []
        self.savePhotos = try container.decodeIfPresent(Bool.self, forKey: .savePhotos) ?? true
    }
}

/// One archived event: a message that was deleted or edited, with what it looked like.
public struct AyuGramHistoryEntry: Codable, Equatable {
    public let peerId: Int64
    public let messageId: Int32
    public let peerTitle: String
    public let author: String
    public let text: String
    public let event: String
    public let timestamp: Int32
    public var photoFileName: String?
    public var photoResourceId: String?
    public var authorId: Int64?
    public var messageTimestamp: Int32?
    public var mediaKind: String?
    public var mediaTitle: String?
    public var updatedText: String?
}

private struct AyuGramHistory: Codable {
    var entries: [AyuGramHistoryEntry]
}

private let ayuGramHistoryKey = applicationSpecificPreferencesKey(0x415955)
private let ayuGramHistoryPolicyKey = applicationSpecificPreferencesKey(0x415956)

private let ayuGramHistoryMaxFileBytes: Int64 = 20 * 1024 * 1024
private let ayuGramHistoryMaxKeptBytes: Int64 = 50 * 1024 * 1024
private let ayuGramHistoryMaxTextLength = 4096

private func archiveDirectory(_ mediaBox: MediaBox) -> URL {
    URL(fileURLWithPath: mediaBox.basePath, isDirectory: true).appendingPathComponent("ayu-message-archive", isDirectory: true)
}

/// A file inside the archive directory. The name must be a plain file name, so a record can
/// never point outside the archive.
private func archiveFile(_ mediaBox: MediaBox, name: String) -> URL? {
    guard !name.isEmpty, name == URL(fileURLWithPath: name).lastPathComponent, !name.contains("..") else {
        return nil
    }
    return archiveDirectory(mediaBox).appendingPathComponent(name)
}

private func ayuHistorySize(_ path: String) -> Int64? {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber else {
        return nil
    }
    return size.int64Value
}

/// Applies the retention rules: 30 days, 200 records, 200 MB of archived media. Expired
/// records take their kept copies with them, except in chats the user keeps as deleted chats.
private func pruneHistory(_ history: inout AyuGramHistory, transaction: Transaction, mediaBox: MediaBox) {
    // Retention: 30 days, 200 records, 200 MB of archived media.
    let maxAge: Int32 = 30 * 24 * 60 * 60
    let maxRecords = 200
    let maxArchiveBytes: Int64 = 200 * 1024 * 1024
    let before = history.entries
    let threshold = Int32(Date().timeIntervalSince1970) - maxAge
    history.entries.removeAll { $0.timestamp < threshold }
    history.entries = Array(history.entries.suffix(maxRecords))

    let deletedChats = ayuGramDeletedChatPeers(transaction: transaction)
    let stillRecorded = Set(history.entries.filter { $0.event == "deleted" }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
    let expired = Set(before.filter { $0.event == "deleted" && $0.timestamp < threshold && !deletedChats.contains($0.peerId) }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) }).subtracting(stillRecorded)
    let tombstones = expired.filter { transaction.getMessage($0)?.ayuHistory?.deletedAt != nil }
    transaction.deleteMessages(Array(tombstones), forEachMedia: { _ in })

    let editedBefore = Set(before.filter { $0.event == "edited" }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
    let editedKept = Set(history.entries.filter { $0.event == "edited" }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
    ayuGramClearLocalEditMarker(transaction: transaction, ids: editedBefore.subtracting(editedKept))

    // Newest records keep their files; older ones lose the media but stay as text.
    let referenced = Set(history.entries.compactMap { $0.photoFileName })
    let directory = archiveDirectory(mediaBox)
    var total: Int64 = 0
    for entry in history.entries.reversed() {
        guard let name = entry.photoFileName, let url = archiveFile(mediaBox, name: name), let size = ayuHistorySize(url.path) else {
            continue
        }
        total += size
        if total > maxArchiveBytes {
            try? FileManager.default.removeItem(at: url)
            if let index = history.entries.firstIndex(of: entry) {
                history.entries[index].photoFileName = nil
            }
        }
    }
    for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where !referenced.contains(url.lastPathComponent) {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Downloads the media of new messages in the archived chats right away, so a deletion keeps
/// them even if the chat was never opened.
func ayuGramPrefetchHistoryMedia(postbox: Postbox, ids: [MessageId]) {
    guard AyuGramSettings.shared.snapshot.messageHistory, !ids.isEmpty else {
        return
    }
    let mediaBox = postbox.mediaBox
    let _ = (postbox.transaction { transaction -> [(Message, Media, MediaResource, MediaResourceUserContentType)] in
        let policy = transaction.getPreferencesEntry(key: ayuGramHistoryPolicyKey)?.get(AyuGramHistoryPolicy.self) ?? AyuGramHistoryPolicy()
        let selected = Set(policy.selectedChats)
        guard policy.savePhotos, !selected.isEmpty else {
            return []
        }
        var items: [(Message, Media, MediaResource, MediaResourceUserContentType)] = []
        for id in ids where selected.contains(id.peerId.toInt64()) && ayuGramIsHistoryCandidate(transaction: transaction, id: id) {
            guard let message = transaction.getMessage(id) else {
                continue
            }
            for media in message.media {
                if let image = media as? TelegramMediaImage, let representation = largestImageRepresentation(image.representations) {
                    items.append((message, image, representation.resource, .image))
                } else if let file = media as? TelegramMediaFile, !file.isSticker, let size = file.size, size <= ayuGramHistoryMaxFileBytes,
                          file.isVideo || file.isAnimated || file.isVoice || file.isInstantVideo || file.mimeType.hasPrefix("image/") {
                    items.append((message, file, file.resource, MediaResourceUserContentType(file: file)))
                }
            }
        }
        return items
    }
    |> deliverOnMainQueue).startStandalone(next: { items in
        for (message, media, resource, contentType) in items {
            let _ = fetchedMediaResource(mediaBox: mediaBox, userLocation: .peer(message.id.peerId), userContentType: contentType, reference: .media(media: .message(message: MessageReference(message), media: media), resource: resource)).startStandalone()
        }
    })
}

/// A playable extension for a file whose name has none.
private func ayuGramFileExtension(_ file: TelegramMediaFile) -> String {
    if file.isVoice { return "ogg" }
    if file.isVideo || file.isInstantVideo || file.isAnimated { return "mp4" }
    switch file.mimeType.lowercased() {
    case "image/jpeg", "image/jpg": return "jpg"
    case "image/png": return "png"
    case "image/gif": return "gif"
    case "image/webp": return "webp"
    case "image/heic": return "heic"
    case "audio/mpeg", "audio/mp3": return "mp3"
    case "audio/ogg", "audio/opus": return "ogg"
    case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
    case "application/pdf": return "pdf"
    default: return "bin"
    }
}

/// Messages Message history may archive: cloud messages outside secret chats, not protected,
/// without secret or self-destructing media.
func ayuGramIsHistoryCandidate(transaction: Transaction, id: MessageId) -> Bool {
    guard id.namespace == Namespaces.Message.Cloud, id.peerId.namespace != Namespaces.Peer.SecretChat,
          let message = transaction.getMessage(id), !message.isCopyProtected(), !message.containsSecretMedia,
          !message.attributes.contains(where: { $0 is AutoclearTimeoutMessageAttribute }) else {
        return false
    }
    return !message.text.isEmpty || !message.media.isEmpty
}

/// Messages Save Deleted Messages keeps outside Message history: everything except action
/// messages, including secret chats and one-time or timer content.
func ayuGramIsRetainable(transaction: Transaction, id: MessageId) -> Bool {
    guard id.namespace == Namespaces.Message.Cloud || id.peerId.namespace == Namespaces.Peer.SecretChat,
          let message = transaction.getMessage(id), !message.media.contains(where: { $0 is TelegramMediaAction }) else {
        return false
    }
    return !message.text.isEmpty || !message.media.isEmpty
}

/// Records `ids` as `event` for the archived chats, copying their media when the policy says so.
/// Returns the ids that are now recorded, so the caller knows what it may keep.
@discardableResult
func ayuGramRecordHistory(transaction: Transaction, mediaBox: MediaBox, ids: [MessageId], event: String) -> Set<MessageId> {
    guard AyuGramSettings.shared.snapshot.messageHistory else {
        return []
    }
    let policy = transaction.getPreferencesEntry(key: ayuGramHistoryPolicyKey)?.get(AyuGramHistoryPolicy.self) ?? AyuGramHistoryPolicy()
    let selected = Set(policy.selectedChats)
    guard !selected.isEmpty else {
        return []
    }
    var history = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self) ?? AyuGramHistory(entries: [])
    let now = Int32(Date().timeIntervalSince1970)
    var recorded = Set<MessageId>()
    for id in ids {
        guard selected.contains(id.peerId.toInt64()), ayuGramIsHistoryCandidate(transaction: transaction, id: id), let message = transaction.getMessage(id) else {
            continue
        }
        if event == "deleted", message.ayuHistory?.deletedAt != nil {
            recorded.insert(id)
            continue
        }
        var kind = "photo"
        var mediaTitle: String?
        var fileExtension = "jpg"
        var source: String?
        var resourceId: String?
        if policy.savePhotos {
            for image in message.media.compactMap({ $0 as? TelegramMediaImage }) {
                for representation in image.representations.sorted(by: { $0.dimensions.width * $0.dimensions.height > $1.dimensions.width * $1.dimensions.height }) {
                    if let path = mediaBox.completedResourcePath(representation.resource) {
                        source = path
                        resourceId = representation.resource.id.stringRepresentation
                        break
                    }
                }
                if source != nil {
                    break
                }
            }
            if source == nil {
                for file in message.media.compactMap({ $0 as? TelegramMediaFile }) {
                    guard let path = mediaBox.completedResourcePath(file.resource) else {
                        continue
                    }
                    source = path
                    resourceId = file.resource.id.stringRepresentation
                    // Pictures sent as files, GIFs, round videos and voice messages keep their kind.
                    kind = file.isInstantVideo ? "round" : file.isVoice ? "voice" : file.isAnimated ? "gif" : file.isVideo ? "video" : file.mimeType.hasPrefix("image/") ? "photo" : "file"
                    mediaTitle = file.fileName
                    if file.isVoice || file.isInstantVideo, let duration = file.duration {
                        let seconds = Int(duration.rounded())
                        mediaTitle = String(format: "%d:%02d", seconds / 60, seconds % 60)
                    }
                    let suffix = URL(fileURLWithPath: file.fileName ?? "").pathExtension
                    fileExtension = !suffix.isEmpty && suffix.count <= 10 && suffix.allSatisfy({ $0.isLetter || $0.isNumber }) ? suffix : ayuGramFileExtension(file)
                    break
                }
            }
        }
        let text = String(message.text.prefix(ayuGramHistoryMaxTextLength))
        guard !text.isEmpty || source != nil else {
            continue
        }
        if let previous = history.entries.last(where: { $0.peerId == id.peerId.toInt64() && $0.messageId == id.id && $0.event == event }), previous.text == text, previous.photoResourceId == resourceId {
            recorded.insert(id)
            continue
        }
        var fileName: String?
        if let source, let size = ayuHistorySize(source), size <= ayuGramHistoryMaxFileBytes {
            let name = UUID().uuidString + "." + fileExtension
            let directory = archiveDirectory(mediaBox)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var excluded = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? excluded.setResourceValues(values)
                if let destination = archiveFile(mediaBox, name: name) {
                    try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: destination)
                    fileName = name
                }
            } catch {
                fileName = nil
            }
        }
        guard !text.isEmpty || fileName != nil else {
            continue
        }
        history.entries.append(AyuGramHistoryEntry(peerId: id.peerId.toInt64(), messageId: id.id, peerTitle: String((transaction.getPeer(id.peerId)?.debugDisplayTitle ?? "").prefix(256)), author: String((message.author?.debugDisplayTitle ?? "").prefix(256)), text: text, event: event, timestamp: now, photoFileName: fileName, photoResourceId: resourceId, authorId: message.author?.id.toInt64(), messageTimestamp: message.timestamp, mediaKind: kind, mediaTitle: mediaTitle))
        recorded.insert(id)
    }
    pruneHistory(&history, transaction: transaction, mediaBox: mediaBox)
    transaction.setPreferencesEntry(key: ayuGramHistoryKey, value: PreferencesEntry(history))
    let kept = Set(history.entries.filter { $0.event == event }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
    return recorded.intersection(kept)
}

func ayuGramCompleteEditSnapshot(transaction: Transaction, id: MessageId, updatedText: String) {
    guard var history = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self), let index = history.entries.lastIndex(where: { $0.peerId == id.peerId.toInt64() && $0.messageId == id.id && $0.event == "edited" }) else {
        return
    }
    history.entries[index].updatedText = String(updatedText.prefix(ayuGramHistoryMaxTextLength))
    transaction.setPreferencesEntry(key: ayuGramHistoryKey, value: PreferencesEntry(history))
}

/// Copies a cached resource out of the cache into a file that survives a cache clear.
private func ayuGramKeptCopy(mediaBox: MediaBox, resource: MediaResource, fallbackExtension: String) -> LocalFileReferenceMediaResource? {
    guard let path = mediaBox.completedResourcePath(resource), let size = ayuHistorySize(path), size > 0, size <= ayuGramHistoryMaxKeptBytes else {
        return nil
    }
    let directory = URL(fileURLWithPath: mediaBox.basePath, isDirectory: true).appendingPathComponent("ayu-kept-media", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        let destination = directory.appendingPathComponent(UUID().uuidString + "." + fallbackExtension)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: destination)
        return LocalFileReferenceMediaResource(localFilePath: destination.path, randomId: Int64.random(in: Int64.min ... Int64.max), size: size)
    } catch {
        return nil
    }
}

/// Points a kept message at copies of its media, so clearing the cache does not empty it.
func ayuGramKeptMedia(mediaBox: MediaBox, media: [Media]) -> [Media] {
    media.map { item -> Media in
        if let image = item as? TelegramMediaImage, !(largestImageRepresentation(image.representations)?.resource is LocalFileReferenceMediaResource) {
            for representation in image.representations.sorted(by: { $0.dimensions.width * $0.dimensions.height > $1.dimensions.width * $1.dimensions.height }) {
                if let resource = ayuGramKeptCopy(mediaBox: mediaBox, resource: representation.resource, fallbackExtension: "jpg") {
                    let local = TelegramMediaImageRepresentation(dimensions: representation.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: representation.immediateThumbnailData)
                    return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: resource.randomId), representations: [local], immediateThumbnailData: image.immediateThumbnailData, emojiMarkup: image.emojiMarkup, reference: nil, partialReference: nil, flags: image.flags)
                }
            }
            return item
        }
        if let file = item as? TelegramMediaFile, !(file.resource is LocalFileReferenceMediaResource), !file.isSticker, !file.isAnimatedSticker, !file.isVideoSticker, !file.isCustomEmoji {
            if let resource = ayuGramKeptCopy(mediaBox: mediaBox, resource: file.resource, fallbackExtension: ayuGramFileExtension(file)) {
                return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: resource.randomId), partialReference: nil, resource: resource, previewRepresentations: file.previewRepresentations, videoThumbnails: file.videoThumbnails, videoCover: file.videoCover, immediateThumbnailData: file.immediateThumbnailData, mimeType: file.mimeType, size: file.size, attributes: file.attributes, alternativeRepresentations: [])
            }
        }
        return item
    }
}

/// Swaps the media of a kept message for the archived copy, when there is one.
func ayuGramRetainedMedia(transaction: Transaction, mediaBox: MediaBox, message: Message) -> [Media] {
    guard let history = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self),
          let entry = history.entries.last(where: { $0.peerId == message.id.peerId.toInt64() && $0.messageId == message.id.id && $0.event == "deleted" }),
          let name = entry.photoFileName, let sourceId = entry.photoResourceId,
          let url = archiveFile(mediaBox, name: name), let size = ayuHistorySize(url.path) else {
        return message.media
    }
    let randomId = Int64.random(in: Int64.min ... Int64.max)
    let resource = LocalFileReferenceMediaResource(localFilePath: url.path, randomId: randomId, size: size)
    return message.media.map { media in
        if let image = media as? TelegramMediaImage, let representation = image.representations.first(where: { $0.resource.id.stringRepresentation == sourceId }) {
            let local = TelegramMediaImageRepresentation(dimensions: representation.dimensions, resource: resource, progressiveSizes: [], immediateThumbnailData: representation.immediateThumbnailData)
            return TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: randomId), representations: [local], immediateThumbnailData: image.immediateThumbnailData, emojiMarkup: image.emojiMarkup, reference: nil, partialReference: nil, flags: image.flags)
        }
        if let file = media as? TelegramMediaFile, file.resource.id.stringRepresentation == sourceId {
            return TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: randomId), partialReference: nil, resource: resource, previewRepresentations: file.previewRepresentations, videoThumbnails: file.videoThumbnails, videoCover: file.videoCover, immediateThumbnailData: file.immediateThumbnailData, mimeType: file.mimeType, size: file.size, attributes: file.attributes, alternativeRepresentations: [])
        }
        return media
    }
}

public extension TelegramEngine {
    func ayuGramHistoryPolicy() -> Signal<(AyuGramHistoryPolicy, [EnginePeer]), NoError> {
        return self.account.postbox.transaction { transaction in
            let policy = transaction.getPreferencesEntry(key: ayuGramHistoryPolicyKey)?.get(AyuGramHistoryPolicy.self) ?? AyuGramHistoryPolicy()
            return (policy, policy.selectedChats.compactMap { transaction.getPeer(PeerId($0)).map(EnginePeer.init) })
        }
    }

    func ayuGramSetHistoryPolicy(_ policy: AyuGramHistoryPolicy) -> Signal<Void, NoError> {
        return self.account.postbox.transaction { transaction in
            var policy = policy
            policy.selectedChats = Array(Set(policy.selectedChats)).sorted()
            transaction.setPreferencesEntry(key: ayuGramHistoryPolicyKey, value: PreferencesEntry(policy))
        }
    }

    func ayuGramArchivedPhotoURL(_ name: String) -> URL? {
        archiveFile(self.account.postbox.mediaBox, name: name)
    }

    /// Removes one record. When it was the last record of a deleted message, its local copy and
    /// archived file go too.
    func ayuGramDeleteHistoryEntry(peerId: Int64, messageId: Int32, event: String, timestamp: Int32) -> Signal<Void, NoError> {
        return self.account.postbox.transaction { transaction in
            guard var history = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self),
                  let index = history.entries.firstIndex(where: { $0.peerId == peerId && $0.messageId == messageId && $0.event == event && $0.timestamp == timestamp }) else {
                return
            }
            history.entries.remove(at: index)
            let id = MessageId(peerId: PeerId(peerId), namespace: Namespaces.Message.Cloud, id: messageId)
            if !history.entries.contains(where: { $0.peerId == peerId && $0.messageId == messageId && $0.event == event }) {
                if event == "deleted", transaction.getMessage(id)?.ayuHistory?.deletedAt != nil {
                    transaction.deleteMessages([id], forEachMedia: { _ in })
                } else if event == "edited" {
                    ayuGramClearLocalEditMarker(transaction: transaction, ids: [id])
                }
            }
            pruneHistory(&history, transaction: transaction, mediaBox: self.account.postbox.mediaBox)
            transaction.setPreferencesEntry(key: ayuGramHistoryKey, value: PreferencesEntry(history))
        }
    }

    /// The archived records, newest first.
    func ayuGramMessageHistory() -> Signal<[AyuGramHistoryEntry], NoError> {
        return self.account.postbox.transaction { transaction -> Void in
            var history = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self) ?? AyuGramHistory(entries: [])
            pruneHistory(&history, transaction: transaction, mediaBox: self.account.postbox.mediaBox)
            transaction.setPreferencesEntry(key: ayuGramHistoryKey, value: PreferencesEntry(history))
        }
        |> mapToSignal { _ in
            self.account.postbox.preferencesView(keys: [ayuGramHistoryKey])
            |> map { view in Array((view.values[ayuGramHistoryKey]?.get(AyuGramHistory.self)?.entries ?? []).reversed()) }
        }
    }

    /// The versions of one message: its archived records, or, in a chat outside Message history,
    /// the text kept on the message before its first edit.
    func ayuGramMessageVersions(messageId: MessageId) -> Signal<[AyuGramHistoryEntry], NoError> {
        return combineLatest(self.ayuGramMessageHistory(), self.account.postbox.messageView(messageId))
        |> map { entries, view -> [AyuGramHistoryEntry] in
            let records = entries.filter { $0.peerId == messageId.peerId.toInt64() && $0.messageId == messageId.id }
            guard !records.contains(where: { $0.event == "edited" }), let message = view.message, let history = message.ayuHistory,
                  let editedAt = history.editedAt, !history.originalText.isEmpty, history.originalText != message.text else {
                return records
            }
            let peerTitle = message.peers[message.id.peerId].map { String($0.debugDisplayTitle.prefix(256)) } ?? ""
            let author = String((message.author?.debugDisplayTitle ?? "").prefix(256))
            let original = AyuGramHistoryEntry(peerId: messageId.peerId.toInt64(), messageId: messageId.id, peerTitle: peerTitle, author: author, text: history.originalText, event: "edited", timestamp: editedAt, photoFileName: nil, photoResourceId: nil, authorId: message.author?.id.toInt64(), messageTimestamp: message.timestamp, mediaKind: nil, mediaTitle: nil, updatedText: message.text)
            return [original] + records
        }
    }

    /// Drops every record and its kept copies. Deleted chats keep theirs until removed there.
    func ayuGramClearMessageHistory() -> Signal<Void, NoError> {
        return self.account.postbox.transaction { transaction in
            let empty = AyuGramHistory(entries: [])
            let old = transaction.getPreferencesEntry(key: ayuGramHistoryKey)?.get(AyuGramHistory.self) ?? empty
            let deletedChats = ayuGramDeletedChatPeers(transaction: transaction)
            let deleted = Set(old.entries.filter { $0.event == "deleted" && !deletedChats.contains($0.peerId) }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
            transaction.deleteMessages(Array(deleted.filter { transaction.getMessage($0)?.ayuHistory?.deletedAt != nil }), forEachMedia: { _ in })
            let edited = Set(old.entries.filter { $0.event == "edited" }.map { MessageId(peerId: PeerId($0.peerId), namespace: Namespaces.Message.Cloud, id: $0.messageId) })
            ayuGramClearLocalEditMarker(transaction: transaction, ids: edited)
            var cleared = empty
            pruneHistory(&cleared, transaction: transaction, mediaBox: self.account.postbox.mediaBox)
            transaction.setPreferencesEntry(key: ayuGramHistoryKey, value: nil)
        }
    }
}
