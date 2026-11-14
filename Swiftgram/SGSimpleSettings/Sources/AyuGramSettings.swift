import Foundation

/// What Ghost Mode hides. Every flag is independent; `ghostMode` turns them all on at once.
public struct AyuGramPrivacySettings: Codable, Equatable {
    public var ghostMode = false
    public var antiRead = false
    public var antiOnline = false
    public var antiTyping = false
    public var antiRecording = false
    public var antiUploading = false
    public var storyPrivacy = false
    /// Keeps deleted and edited messages of the chosen chats. A real switch: when off nothing is
    /// archived and nothing extra is kept.
    public var messageHistory = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case ghostMode, antiRead, antiOnline, antiTyping, antiRecording, antiUploading, storyPrivacy, messageHistory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AyuGramPrivacySettings()
        self.ghostMode = try container.decodeIfPresent(Bool.self, forKey: .ghostMode) ?? defaults.ghostMode
        self.antiRead = try container.decodeIfPresent(Bool.self, forKey: .antiRead) ?? defaults.antiRead
        self.antiOnline = try container.decodeIfPresent(Bool.self, forKey: .antiOnline) ?? defaults.antiOnline
        self.antiTyping = try container.decodeIfPresent(Bool.self, forKey: .antiTyping) ?? defaults.antiTyping
        self.antiRecording = try container.decodeIfPresent(Bool.self, forKey: .antiRecording) ?? defaults.antiRecording
        self.antiUploading = try container.decodeIfPresent(Bool.self, forKey: .antiUploading) ?? defaults.antiUploading
        self.storyPrivacy = try container.decodeIfPresent(Bool.self, forKey: .storyPrivacy) ?? defaults.storyPrivacy
        self.messageHistory = try container.decodeIfPresent(Bool.self, forKey: .messageHistory) ?? defaults.messageHistory
    }

    public var suppressRead: Bool { ghostMode || antiRead }
    public var suppressOnline: Bool { ghostMode || antiOnline }
    public var suppressTyping: Bool { ghostMode || antiTyping }
    public var suppressRecording: Bool { ghostMode || antiRecording }
    public var suppressUploading: Bool { ghostMode || antiUploading }
    public var suppressStoryViews: Bool { ghostMode || storyPrivacy }
}

/// Device-wide preferences, owned by Swiftgram's settings store. One encoded snapshot per group
/// keeps updates atomic across networking queues.
public final class AyuGramSettings {
    public static var shared: AyuGramSettings { SGSimpleSettings.shared.ayuGram }
    public static let didChange = Notification.Name("Swiftgram.AyuGramSettings.didChange")

    private let defaults: UserDefaults
    /// App group copy of the privacy snapshot: extensions cannot read the app's standard defaults,
    /// and the notification service needs Save Deleted Messages.
    private let shared: UserDefaults?
    private let lock = NSLock()

    private let privacyKey = "swiftgram.ayuGram.privacy.v1"
    private let extraKey = "swiftgram.ayuGram.extra.v1"
    private let clientKey = "swiftgram.ayuGram.client.v1"

    // Read on hot paths (copy-protection per message, every peer's emoji status), so decoded
    // values stay in memory until this store changes them.
    private var extraCache: AyuGramExtraSettings?
    private var privacyCache: AyuGramPrivacySettings?
    private var clientCache: AyuGramClientSettings?
    private var statusCache: [Int64: AyuGramLocalStatus?] = [:]

    public init(defaults: UserDefaults = .standard, shared: UserDefaults? = nil) {
        self.defaults = defaults
        self.shared = shared
    }

    public var snapshot: AyuGramPrivacySettings {
        lock.lock()
        defer { lock.unlock() }
        return readSnapshot()
    }

    /// Caller holds the lock.
    private func readSnapshot() -> AyuGramPrivacySettings {
        if let cached = privacyCache {
            return cached
        }
        guard let data = defaults.data(forKey: privacyKey) else {
            // An extension has only the app group copy, and reads it again every time: the
            // extension process outlives changes made in the app.
            return shared?.data(forKey: privacyKey).flatMap { try? JSONDecoder().decode(AyuGramPrivacySettings.self, from: $0) } ?? AyuGramPrivacySettings()
        }
        // Settings saved before the group copy existed reach it on the first read.
        if let shared, shared.data(forKey: privacyKey) != data {
            shared.set(data, forKey: privacyKey)
        }
        let value = (try? JSONDecoder().decode(AyuGramPrivacySettings.self, from: data)) ?? AyuGramPrivacySettings()
        privacyCache = value
        return value
    }

    public func update(_ transform: (inout AyuGramPrivacySettings) -> Void) {
        lock.lock()
        var value = readSnapshot()
        transform(&value)
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: privacyKey)
            shared?.set(data, forKey: privacyKey)
        }
        privacyCache = value
        lock.unlock()
        // Notify outside the lock: observers may read the snapshot.
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

public struct AyuGramClientSettings: Codable, Equatable {
    public var localPremium = false
    public init() {}
    public var pinnedChatLimit: Int32 { 2000 }
}

public extension AyuGramSettings {
    var client: AyuGramClientSettings {
        lock.lock()
        defer { lock.unlock() }
        return readClient()
    }

    /// Caller holds the lock.
    private func readClient() -> AyuGramClientSettings {
        if let cached = clientCache {
            return cached
        }
        let value = defaults.data(forKey: clientKey).flatMap { try? JSONDecoder().decode(AyuGramClientSettings.self, from: $0) } ?? AyuGramClientSettings()
        clientCache = value
        return value
    }

    func updateClient(_ transform: (inout AyuGramClientSettings) -> Void) {
        lock.lock()
        var value = readClient()
        transform(&value)
        if let encoded = try? JSONEncoder().encode(value) {
            defaults.set(encoded, forKey: clientKey)
        }
        clientCache = value
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

/// A locally chosen emoji status, valid only on this device.
public struct AyuGramLocalStatus: Codable, Equatable {
    public var fileId: Int64?
    public var expirationDate: Int32?
    public init(fileId: Int64?, expirationDate: Int32?) {
        self.fileId = fileId
        self.expirationDate = expirationDate
    }
}

public extension AyuGramSettings {
    func localStatus(peerId: Int64) -> AyuGramLocalStatus? {
        lock.lock()
        defer { lock.unlock() }
        guard readClient().localPremium else {
            return nil
        }
        let status: AyuGramLocalStatus?
        if let cached = statusCache[peerId] {
            status = cached
        } else {
            status = defaults.data(forKey: "swiftgram.ayuGram.status.v1.\(peerId)").flatMap { try? JSONDecoder().decode(AyuGramLocalStatus.self, from: $0) }
            statusCache[peerId] = .some(status)
        }
        guard let status else {
            return nil
        }
        if let expiry = status.expirationDate, Int64(expiry) <= Int64(Date().timeIntervalSince1970) {
            return nil
        }
        return status
    }

    func setLocalStatus(peerId: Int64, status: AyuGramLocalStatus?) {
        lock.lock()
        let key = "swiftgram.ayuGram.status.v1.\(peerId)"
        if let status, let data = try? JSONEncoder().encode(status) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        statusCache[peerId] = .some(status)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

/// Options added after the first snapshots. Decoding keeps defaults for missing keys, so a new
/// field never resets a stored choice.
public struct AyuGramExtraSettings: Codable, Equatable {
    /// Save, copy, share and forward content of protected chats. Off by default: the other side
    /// asked for the restriction.
    public var ignoreCopyProtection = false
    /// Screenshots of protected and secret content. Off by default so secret-chat screenshot
    /// notices keep working.
    public var allowScreenshots = false
    /// While the online status is hidden, report offline after each sent message.
    public var offlineAfterSending = true
    /// While read receipts are hidden, a sent message still reads that chat.
    public var readOnSend = true
    /// Ghost Mode item in the chat list long-press menu.
    public var ghostQuickToggle = true
    /// 0 never silent, 1 silent in Ghost Mode, 2 always silent.
    public var silentSending: Int32 = 0
    public var scheduleInGhost = false
    public var disableAds = true
    public var disableLinkWarning = false
    public var disableGreetingSticker = false
    public var dimDeletedMessages = false
    public var repeatMessage = true
    public var confirmStickers = false
    public var confirmGifs = false
    public var confirmReadReceipt = true

    public var sendsSilently: Bool {
        silentSending == 2 || (silentSending == 1 && AyuGramSettings.shared.snapshot.ghostMode)
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AyuGramExtraSettings()
        self.ignoreCopyProtection = try container.decodeIfPresent(Bool.self, forKey: .ignoreCopyProtection) ?? defaults.ignoreCopyProtection
        self.allowScreenshots = try container.decodeIfPresent(Bool.self, forKey: .allowScreenshots) ?? defaults.allowScreenshots
        self.offlineAfterSending = try container.decodeIfPresent(Bool.self, forKey: .offlineAfterSending) ?? defaults.offlineAfterSending
        self.readOnSend = try container.decodeIfPresent(Bool.self, forKey: .readOnSend) ?? defaults.readOnSend
        self.ghostQuickToggle = try container.decodeIfPresent(Bool.self, forKey: .ghostQuickToggle) ?? defaults.ghostQuickToggle
        self.silentSending = try container.decodeIfPresent(Int32.self, forKey: .silentSending) ?? defaults.silentSending
        self.scheduleInGhost = try container.decodeIfPresent(Bool.self, forKey: .scheduleInGhost) ?? defaults.scheduleInGhost
        self.disableAds = try container.decodeIfPresent(Bool.self, forKey: .disableAds) ?? defaults.disableAds
        self.disableLinkWarning = try container.decodeIfPresent(Bool.self, forKey: .disableLinkWarning) ?? defaults.disableLinkWarning
        self.disableGreetingSticker = try container.decodeIfPresent(Bool.self, forKey: .disableGreetingSticker) ?? defaults.disableGreetingSticker
        self.dimDeletedMessages = try container.decodeIfPresent(Bool.self, forKey: .dimDeletedMessages) ?? defaults.dimDeletedMessages
        self.repeatMessage = try container.decodeIfPresent(Bool.self, forKey: .repeatMessage) ?? defaults.repeatMessage
        self.confirmStickers = try container.decodeIfPresent(Bool.self, forKey: .confirmStickers) ?? defaults.confirmStickers
        self.confirmGifs = try container.decodeIfPresent(Bool.self, forKey: .confirmGifs) ?? defaults.confirmGifs
        self.confirmReadReceipt = try container.decodeIfPresent(Bool.self, forKey: .confirmReadReceipt) ?? defaults.confirmReadReceipt
    }
}

public extension AyuGramSettings {
    /// UserDefaults mirror read by the Objective-C screenshot protection helper.
    static let allowScreenshotsDefaultsKey = "AyuGramAllowScreenshots"

    var extra: AyuGramExtraSettings {
        lock.lock()
        defer { lock.unlock() }
        if let cached = extraCache {
            return cached
        }
        let value = defaults.data(forKey: extraKey).flatMap { try? JSONDecoder().decode(AyuGramExtraSettings.self, from: $0) } ?? AyuGramExtraSettings()
        extraCache = value
        return value
    }

    func updateExtra(_ transform: (inout AyuGramExtraSettings) -> Void) {
        lock.lock()
        var value = extraCache ?? defaults.data(forKey: extraKey).flatMap { try? JSONDecoder().decode(AyuGramExtraSettings.self, from: $0) } ?? AyuGramExtraSettings()
        transform(&value)
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: extraKey)
        }
        defaults.set(value.allowScreenshots, forKey: Self.allowScreenshotsDefaultsKey)
        extraCache = value
        lock.unlock()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Ghost Mode switch used by the quick toggles outside the settings screen.
    func setGhostMode(_ enabled: Bool) {
        update { $0.ghostMode = enabled }
    }
}
