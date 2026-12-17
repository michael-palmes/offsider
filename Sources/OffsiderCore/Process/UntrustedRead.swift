import Darwin
import Foundation

/// Reads a file another process may have planted: never follows a final symlink, never blocks on a FIFO, never reads a device, never past a cap.
public enum UntrustedRead {
    /// Enough for any `config.ini`, pid file or key listing Offsider reads.
    public static let defaultMaxBytes = 1 << 20

    public enum Failure: Error, Equatable, Sendable {
        /// Nothing at the path.
        case missing
        /// The last path component is a symlink.
        case symlink
        /// A FIFO, socket, device or folder rather than a regular file.
        case notRegularFile
        /// Larger than the caller's cap.
        case tooLarge(maxBytes: Int)
        /// Owned by someone other than the owner the caller named.
        case notOwned
        /// `open`, `fstat` or `read` failed with this `errno`.
        case system(code: Int32)
    }

    /// The file's bytes, at most `maxBytes`; a larger file is refused unless `truncate`, which keeps its first `maxBytes`.
    public static func data(atPath path: String, maxBytes: Int = defaultMaxBytes, truncate: Bool = false) throws(Failure) -> Data {
        try read(unsafe open(path, openFlags), owner: nil, maxBytes: maxBytes, truncate: truncate)
    }

    /// `data(atPath:)` for `name` in the open folder `folder`, so the folder its caller checked is the one read; with `owner`, a file that user does not own is refused.
    public static func data(named name: String, inFolder folder: Int32, owner: uid_t? = nil, maxBytes: Int = defaultMaxBytes, truncate: Bool = false) throws(Failure) -> Data {
        try read(unsafe openat(folder, name, openFlags), owner: owner, maxBytes: maxBytes, truncate: truncate)
    }

    static let openFlags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC

    private static func read(_ descriptor: Int32, owner: uid_t?, maxBytes: Int, truncate: Bool) throws(Failure) -> Data {
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: throw .missing
            case ELOOP: throw .symlink
            default: throw .system(code: errno)
            }
        }
        defer { close(descriptor) }
        var status = stat()
        guard unsafe fstat(descriptor, &status) == 0 else { throw .system(code: errno) }
        guard (status.st_mode & S_IFMT) == S_IFREG else { throw .notRegularFile }
        if let owner, status.st_uid != owner { throw .notOwned }
        let cap = max(0, maxBytes)
        if !truncate, status.st_size > off_t(cap) { throw .tooLarge(maxBytes: cap) }

        let limit = truncate ? cap : cap + 1
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: min(65_536, max(1, limit)))
        while data.count < limit {
            let wanted = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { unsafe Darwin.read(descriptor, $0.baseAddress, wanted) }
            if count < 0 {
                if errno == EINTR { continue }
                throw .system(code: errno)
            }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        guard data.count <= cap else { throw .tooLarge(maxBytes: cap) }
        return data
    }

    /// `data(atPath:)` as an optional, for callers that treat any refusal as "no file".
    public static func contents(atPath path: String, maxBytes: Int = defaultMaxBytes, truncate: Bool = false) -> Data? {
        try? data(atPath: path, maxBytes: maxBytes, truncate: truncate)
    }

    /// A property list whose root is a dictionary, such as an app's `Info.plist`; nil when it is refused, missing or not a dictionary.
    public static func propertyList(atPath path: String, maxBytes: Int = defaultMaxBytes) -> [String: Any]? {
        guard let data = contents(atPath: path, maxBytes: maxBytes) else { return nil }
        return unsafe (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
