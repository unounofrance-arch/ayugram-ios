import Foundation

/// A small on-device log of session events (logouts, network state), meant to be read and
/// shared by the user. Counts and states only: no account, chat or message identifiers.
public enum AyuGramSessionLog {
    private static let queue = DispatchQueue(label: "AyuGramSessionLog")
    private static let maxBytes = 256 * 1024
    private static let fileName = "ayu-session.log"

    public static var path: String? {
        // Extensions share the app's container; only the app writes the file.
        guard !Bundle.main.bundlePath.hasSuffix(".appex"), let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return nil
        }
        return library.appendingPathComponent(fileName).path
    }

    public static func lastAuthError() -> String {
        UserDefaults.standard.string(forKey: "ayu.lastAuthError") ?? "-"
    }

    public static func log(_ text: String) {
        Logger.shared.log("AyuSession", text)
        guard let path else {
            return
        }
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(build)] \(text)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else {
                return
            }
            var contents = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            contents.append(data)
            if contents.count > maxBytes {
                // Keep the newer half; the old one has scrolled out of usefulness.
                contents = contents.suffix(maxBytes / 2)
            }
            try? contents.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    public static func read() -> String {
        guard let path, let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }
}
