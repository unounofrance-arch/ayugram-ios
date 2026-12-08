import Foundation
import CryptoKit
import Security
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit

/// Push delivery for a sideloaded build.
///
/// Telegram cannot send APNs pushes to a fork: it holds no certificate for our bundle id. It can,
/// however, deliver a Web Push (token type 10) to any HTTPS endpoint. So this device asks the user's
/// own relay for a subscription, hands that endpoint to Telegram, and the relay keeps the private
/// relay, which decrypts each push and forwards it to Bark — the app that owns the APNs
/// certificate. No Apple Developer account is involved, and the banner comes from Bark.
///
/// Everything here is local: the relay address comes from `AyuGramPushConfig.baseURL`, the private
/// key never leaves the device except to that relay.
public enum AyuGramPushConfig {
    private static let defaultsKey = "ayuGram.push.relay"

    /// The relay address, editable in the app: "https://push.example.com". Empty disables push.
    public static var baseURL: String {
        get {
            if let stored = UserDefaults.standard.string(forKey: defaultsKey), !stored.isEmpty {
                return stored
            }
            return compiledBaseURL
        }
        set {
            UserDefaults.standard.set(ayuGramNormalizeRelay(newValue), forKey: defaultsKey)
        }
    }

    /// Baked into the build; the in-app field overrides it.
    public static var compiledBaseURL: String = "https://push.czechcloud.info"
}

/// Accepts "push.example.com", "https://push.example.com/" and returns a usable base URL.
private func ayuGramNormalizeRelay(_ value: String) -> String {
    var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") {
        text.removeLast()
    }
    guard !text.isEmpty else {
        return ""
    }
    if !text.contains("://") {
        text = "https://" + text
    }
    return text
}

/// The Bark key, kept in the Keychain: it is a credential that lets anyone holding it push
/// notifications to this device.
public func ayuGramBarkKey() -> String? {
    guard let data = AyuGramPushKeychain.load(account: "barkKey"), let value = String(data: data, encoding: .utf8), !value.isEmpty else {
        return nil
    }
    return value
}

public func ayuGramSetBarkKey(_ key: String?) {
    let trimmed = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        AyuGramPushKeychain.remove(account: "barkKey")
    } else if let data = trimmed.data(using: .utf8) {
        AyuGramPushKeychain.store(data, account: "barkKey")
    }
}

/// Registers push using the key stored on this device. The key may be absent when the relay
/// holds it, so an empty value still registers.
public func ayuGramEnablePushFromSettings(account: Account) -> Signal<Bool, NoError> {
    ayuGramEnablePush(account: account, barkKey: ayuGramBarkKey() ?? "")
}

private enum AyuGramPushKeychain {
    static let service = "com.ayugram.push"

    static func store(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else {
            return nil
        }
        return result as? Data
    }

    static func remove(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// The subscription this device registered. It holds only public material: the key pair lives on
/// the relay, which is what makes a mismatch between the token in Telegram and the relay impossible.
/// `scheme` marks the relay-owned layout, so an older stored subscription is discarded.
private struct AyuGramPushSubscription: Codable {
    var id: String
    var publicKey: String
    var auth: String
    var endpoint: String
    var scheme: Int
}

/// The subscription file lives in Application Support. Keychain is unreliable for an unsigned
/// build: without the keychain-access-groups entitlement every read fails with -34018, the app
/// generates a fresh key pair, and Telegram keeps pushing to the token it registered earlier.
private func ayuGramSubscriptionFileURL() -> URL? {
    guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
        return nil
    }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("ayugram-push-subscription.json")
}

private func ayuGramLoadSubscription() -> AyuGramPushSubscription? {
    if let url = ayuGramSubscriptionFileURL(), let data = try? Data(contentsOf: url),
       let subscription = try? JSONDecoder().decode(AyuGramPushSubscription.self, from: data) {
        return subscription
    }
    guard let data = AyuGramPushKeychain.load(account: "subscription") else {
        return nil
    }
    return try? JSONDecoder().decode(AyuGramPushSubscription.self, from: data)
}

private func ayuGramSaveSubscription(_ subscription: AyuGramPushSubscription) {
    guard let data = try? JSONEncoder().encode(subscription) else {
        return
    }
    if let url = ayuGramSubscriptionFileURL() {
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    AyuGramPushKeychain.store(data, account: "subscription")
}

/// The public key this device handed to Telegram, so it can be compared with what the relay derives
/// from the private key it was given.
public func ayuGramPushPublicKey() -> String? {
    guard let subscription = ayuGramLoadSubscription(), subscription.scheme == ayuGramPushScheme else {
        return nil
    }
    return subscription.publicKey
}

/// Layout version of the stored subscription: 2 means the relay owns the key pair.
private let ayuGramPushScheme = 2

/// Asks the relay for a subscription. The reply carries the public key and the auth secret; the
/// private key never leaves the server.
private func ayuGramSubscribe(baseURL: String, barkKey: String) -> Signal<AyuGramPushSubscription?, NoError> {
    return Signal { subscriber in
        guard let url = URL(string: "\(baseURL)/subscribe") else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15.0
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["barkKey": barkKey])

        let task = URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data = data,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = object["id"] as? String,
                  let publicKey = object["publicKey"] as? String,
                  let auth = object["auth"] as? String else {
                subscriber.putNext(nil)
                subscriber.putCompletion()
                return
            }
            let subscription = AyuGramPushSubscription(
                id: id,
                publicKey: publicKey,
                auth: auth,
                endpoint: "\(baseURL)/push/\(id)",
                scheme: ayuGramPushScheme
            )
            ayuGramSaveSubscription(subscription)
            subscriber.putNext(subscription)
            subscriber.putCompletion()
        }
        task.resume()
        return ActionDisposable {
            task.cancel()
        }
    }
}

/// The JSON Telegram expects as the token of a Web Push registration.
private func ayuGramSubscriptionJSON(_ subscription: AyuGramPushSubscription) -> String {
    let keys = "{\"p256dh\":\"\(subscription.publicKey)\",\"auth\":\"\(subscription.auth)\"}"
    return "{\"endpoint\":\"\(subscription.endpoint)\",\"keys\":\(keys)}"
}

/// Uploads the subscription keys and the Bark key to the relay. The relay keeps the private key
/// only to decrypt the pushes addressed to this subscription.
private func ayuGramUploadRegistration(_ subscription: AyuGramPushSubscription, barkKey: String, baseURL: String) -> Signal<Void, NoError> {
    return Signal { subscriber in
        guard let url = URL(string: "\(baseURL)/register") else {
            subscriber.putCompletion()
            return EmptyDisposable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15.0
        let payload: [String: String] = [
            "id": subscription.id,
            "auth": subscription.auth,
            "publicKey": subscription.publicKey,
            "barkKey": barkKey
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        let task = URLSession.shared.dataTask(with: request) { _, _, _ in
            subscriber.putCompletion()
        }
        task.resume()
        return ActionDisposable {
            task.cancel()
        }
    }
}

/// The endpoint Telegram currently holds for this device, rebuilt from the relay address so the
/// value can be compared with what the relay sees in its log.
public func ayuGramPushEndpoint() -> String? {
    guard let stored = ayuGramLoadSubscription() else {
        return nil
    }
    let baseURL = AyuGramPushConfig.baseURL
    guard !baseURL.isEmpty else {
        return stored.endpoint
    }
    return "\(baseURL)/push/\(stored.id)"
}

/// Registers this session for Web Push and hands the subscription to the relay together with the
/// Bark key the user copied from the Bark app. An empty key is allowed: the relay may already hold
/// one in its environment, which is the usual setup for a single device.
public func ayuGramEnablePush(account: Account, barkKey: String) -> Signal<Bool, NoError> {
    let baseURL = AyuGramPushConfig.baseURL
    let barkKey = barkKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !baseURL.isEmpty else {
        return .single(false)
    }

    let subscription: Signal<AyuGramPushSubscription?, NoError>
    if let stored = ayuGramLoadSubscription(), stored.scheme == ayuGramPushScheme {
        var updated = stored
        let endpoint = "\(baseURL)/push/\(stored.id)"
        if updated.endpoint != endpoint {
            updated.endpoint = endpoint
            ayuGramSaveSubscription(updated)
        }
        subscription = .single(updated)
    } else {
        // No subscription yet, or one created by an older build whose key pair only existed on the
        // device. Either way the relay is asked for a fresh one, so the token in Telegram and the
        // key on the relay come from the same source.
        subscription = ayuGramSubscribe(baseURL: baseURL, barkKey: barkKey)
    }

    return subscription
    |> mapToSignal { subscription -> Signal<Bool, NoError> in
        guard let subscription else {
            return .single(false)
        }
        let token = ayuGramSubscriptionJSON(subscription)
        let register = account.network.request(Api.functions.account.registerDevice(flags: 0, tokenType: 10, token: token, appSandbox: .boolFalse, secret: Buffer(data: Data()), otherUids: []))
        |> map { _ -> Bool in true }
        |> `catch` { _ -> Signal<Bool, NoError> in .single(false) }

        return register
        |> mapToSignal { registered -> Signal<Bool, NoError> in
            guard registered else {
                return .single(false)
            }
            return ayuGramUploadRegistration(subscription, barkKey: barkKey, baseURL: baseURL)
            |> map { true }
        }
    }
}

/// Removes the subscription from Telegram and forgets the keys.
public func ayuGramDisablePush(account: Account) -> Signal<Void, NoError> {
    guard let subscription = ayuGramLoadSubscription() else {
        return .complete()
    }
    let token = ayuGramSubscriptionJSON(subscription)
    let unregister = account.network.request(Api.functions.account.unregisterDevice(tokenType: 10, token: token, otherUids: []))
    |> `catch` { _ -> Signal<Api.Bool, NoError> in .single(.boolFalse) }
    |> map { _ -> Void in Void() }
    return unregister
    |> mapToSignal { _ -> Signal<Void, NoError> in
        AyuGramPushKeychain.remove(account: "subscription")
        return .complete()
    }
}

private var ayuGramPushActiveTimer: Foundation.Timer?

/// Tells the relay that the app is on screen, so it skips the banner while the chat is open.
/// The relay treats a report as valid for a minute, so it is refreshed while the app stays open.
public func ayuGramPushSetForeground(_ active: Bool) {
    ayuGramPushActiveTimer?.invalidate()
    ayuGramPushActiveTimer = nil
    guard active, !AyuGramPushConfig.baseURL.isEmpty, let subscription = ayuGramLoadSubscription() else {
        return
    }
    func report() {
        guard let url = URL(string: "\(AyuGramPushConfig.baseURL)/active?id=\(subscription.id)") else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10.0
        URLSession.shared.dataTask(with: request) { _, _, _ in }.resume()
    }
    report()
    ayuGramPushActiveTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 45.0, repeats: true) { _ in
        report()
    }
}
