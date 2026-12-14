// The local API's bearer token: 32 random bytes as hex in ~/.config/2fa-auth/api-token, readable only by the user.
// Never log or show the token itself.
import Darwin
import Foundation
import Security

public struct APITokenError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum APIToken {
    public static let fileName = "api-token"

    /// ~/.config/2fa-auth
    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/2fa-auth", isDirectory: true)
    }

    /// 64 lowercase hex characters.
    public static func isValid(_ token: String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Reads the token, or creates it (directory 0700, file 0600) when the file is missing or does not hold a valid
    /// token. Tightens the permissions of an existing directory and file. Refuses symlinks.
    public static func loadOrCreate(in directory: URL = defaultDirectory) throws -> String {
        try prepareDirectory(directory)
        let path = directory.appendingPathComponent(fileName).path
        for _ in 0..<2 {
            if let existing = try read(path) {
                if isValid(existing) { return existing }
                guard unlink(path) == 0 else { throw APITokenError("Could not replace the damaged API token file") }
            }
            if let created = try create(path) { return created }
            // Another process created it in between: read that one.
        }
        throw APITokenError("Could not create the API token file")
    }

    private static func prepareDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw APITokenError("The API token folder is missing or is not a plain folder")
        }
        guard info.st_uid == getuid() else { throw APITokenError("The API token folder belongs to another user") }
        if info.st_mode & 0o777 != 0o700 { chmod(directory.path, 0o700) }
    }

    /// The trimmed contents, or nil when there is no file. Fixes loose permissions on the way.
    private static func read(_ path: String) throws -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw APITokenError("Could not read the API token file")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else {
            throw APITokenError("The API token file is not a plain file of this user")
        }
        if info.st_mode & 0o777 != 0o600 { fchmod(fd, 0o600) }
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = Darwin.read(fd, &buffer, buffer.count)
        guard count >= 0 else { throw APITokenError("Could not read the API token file") }
        return String(decoding: buffer[0..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Writes a new token to a file that is 0600 from the moment it exists; nil when the file appeared meanwhile.
    private static func create(_ path: String) throws -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw APITokenError("Could not create the API token")
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if fd < 0 {
            if errno == EEXIST { return nil }
            throw APITokenError("Could not create the API token file")
        }
        defer { close(fd) }
        let data = Array(token.utf8)
        guard Darwin.write(fd, data, data.count) == data.count else {
            unlink(path)
            throw APITokenError("Could not write the API token file")
        }
        return token
    }
}
