import Foundation

/// AsyncStorage's `manifest.json` on a simulator holds small values inline, so only its key names leave this type, masked and cut.
public enum SimulatorAsyncStorage {
    public static let folder = "RCTAsyncLocalStorage_V1"
    public static let manifest = "manifest.json"
    public static let maximumManifestBytes = 16 * 1024 * 1024
    public static let maximumKeyCharacters = 200

    /// Inside the data container, newest library layout first.
    public static func folders(bundleID: String) -> [String] {
        ["Library/Application Support/\(bundleID)/\(folder)", "Documents/\(folder)"]
    }

    /// The key names, sorted; `.format` for anything but a JSON object.
    public static func keys(fromManifest data: Data) -> AppKeyStore {
        guard let object = try? JSONSerialization.jsonObject(with: data), let manifest = object as? [String: Any] else {
            return AppKeyStore(database: folder, keys: [], unread: .format)
        }
        var cut = 0
        let names = manifest.keys.map { name -> String in
            let masked = LogRedactor.redact(name).text
            guard masked.count > maximumKeyCharacters else { return masked }
            cut += 1
            return String(masked.prefix(maximumKeyCharacters)) + "…"
        }
        return AppKeyStore(database: folder, keys: names.sorted(), cut: cut)
    }

    /// The manifest under `container`, read only when every folder on the way resolves inside it, so a link the app planted reads nothing outside.
    public static func read(container: String, bundleID: String) -> AppKeyStore? {
        guard let root = resolved(container) else { return nil }
        for relative in folders(bundleID: bundleID) {
            let directory = (container as NSString).appendingPathComponent(relative)
            guard let real = resolved(directory) else { continue }
            guard real.hasPrefix(root + "/") else { return AppKeyStore(database: folder, keys: [], unread: .format) }
            let path = (real as NSString).appendingPathComponent(manifest)
            do {
                return keys(fromManifest: try UntrustedRead.data(atPath: path, maxBytes: maximumManifestBytes))
            } catch .missing {
                continue
            } catch .tooLarge {
                return AppKeyStore(database: folder, keys: [], unread: .large)
            } catch {
                return AppKeyStore(database: folder, keys: [], unread: .format)
            }
        }
        return nil
    }

    static func resolved(_ path: String) -> String? {
        guard let real = unsafe realpath(path, nil) else { return nil }
        defer { unsafe free(real) }
        return unsafe String(cString: real)
    }
}
