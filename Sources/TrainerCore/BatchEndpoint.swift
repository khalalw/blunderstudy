import Foundation
#if os(macOS)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Load only the destination explicitly selected or saved on this Mac.
struct BatchEndpoint: Sendable, Equatable {
    static let command = "blunderstudy-worker-v1"
    let workerCommand: String
    let destination: String
    let sshArguments: [String]
    let engineName: String
    let engineSHA256: String
    let workers: Int
    let configPath: String
    private let configBytes: Data
    private let pinBytes: Data
    private let keyFile: KeyFile
    private let previousDeployment: String?

    #if os(macOS)
    var configSHA256: String { SHA256.hash(data: configBytes).map { String(format: "%02x", $0) }.joined() }
    var hostKeySHA256: String { SHA256.hash(data: pinBytes).map { String(format: "%02x", $0) }.joined() }
    #endif

    /// OpenSSH alone reads the identity. Detect replacement and ordinary
    /// file edits using metadata from the descriptor we checked.
    private struct KeyFile: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            #if canImport(Darwin)
            let modified = info.st_mtimespec
            #else
            let modified = info.st_mtim
            #endif
            seconds = modified.tv_sec
            nanoseconds = modified.tv_nsec
        }
    }

    private struct Configuration: Decodable {
        let deployment: String?
        let host: String
        let port: Int
        let identityFile: String
        let knownHostsFile: String
        let engineName: String
        let engineSHA256: String
        let workers: Int
    }

    private struct Invalid: LocalizedError {
        var errorDescription: String? {
            "Check the completed-game worker options, private files and pinned host key."
        }
    }

    static func selected(arguments: [String]) throws -> BatchEndpoint? {
        let option = "--completed-game-worker"
        let consent = "--allow-completed-game-upload"
        let flags = arguments.indices.filter {
            arguments[$0] == option || arguments[$0] == consent ||
                arguments[$0].hasPrefix(option + "=") || arguments[$0].hasPrefix(consent + "=")
        }
        guard !flags.isEmpty else { return nil }
        guard flags.count == 2, arguments.contains(consent),
              let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else {
            throw Invalid()
        }
        // Never include a filename, IP, key or decoder payload in UI errors.
        do { return try BatchEndpoint(file: arguments[index + 1]) }
        catch { throw Invalid() }
    }

    /// Check the original selection against disk immediately before
    /// starting each worker. A rotated host key requires a new opt-in.
    func validateForLaunch() throws {
        guard let current = try? Self(file: configPath, previousDeployment: previousDeployment),
              self == current else { throw Invalid() }
    }

    init(file: String, previousDeployment: String? = Bundle.main.object(forInfoDictionaryKey: "PreviousWorker") as? String) throws {
        let data = try Self.readPrivate(file)
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        // Existing seven-field files pin a different SSH account and forced
        // command. Never probe a second deployment when authentication fails.
        let legacy = config.deployment == nil
        // No field may contain a colon. Counting delimiters also rejects
        // duplicate keys, unknown fields and an explicit null deployment.
        guard legacy || config.deployment == "blunderstudy",
              data.count(where: { $0 == 0x3A }) == (legacy ? 7 : 8),
              Self.privateAddress(config.host), (1...65535).contains(config.port),
              (1...24).contains(config.workers), config.engineName.utf8.count <= 100,
              config.engineName.split(separator: " ").first == "Stockfish",
              config.engineName.utf8.allSatisfy({ (32...126).contains($0) && $0 != 0x3A }),
              config.engineName == config.engineName.trimmingCharacters(in: .whitespaces),
              config.engineSHA256.utf8.count == 64,
              config.engineSHA256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              Set([file, config.identityFile, config.knownHostsFile]).count == 3 else { throw Invalid() }
        let (identity, info) = try Self.openPrivate(config.identityFile)
        try identity.close()
        let pins = try Self.readPrivate(config.knownHostsFile)
        let host = config.port == 22 ? config.host : "[\(config.host)]:\(config.port)"
        guard Self.validPin(pins, host: host) else { throw Invalid() }

        destination = "\(config.host):\(config.port)"
        configPath = file
        configBytes = data
        pinBytes = pins
        keyFile = KeyFile(info)
        engineName = config.engineName
        engineSHA256 = config.engineSHA256.lowercased()
        workers = config.workers
        let account: String
        // Only a locally signed build can supply an earlier deployment name.
        // Neither the worker profile nor the server controls the SSH command.
        self.previousDeployment = legacy ? previousDeployment : nil
        if legacy {
            guard let slug = previousDeployment, slug.utf8.count <= 31,
                  let first = slug.utf8.first, (97...122).contains(first),
                  slug.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
            else { throw Invalid() }
            account = slug.replacingOccurrences(of: "-", with: "")
            workerCommand = "\(slug)-worker-v1"
        } else {
            account = "blunderstudy"
            workerCommand = Self.command
        }
        // Pass each entry to Process as a separate argument. OpenSSH parses
        // -o itself, so preserve spaces in each validated path with quotes.
        sshArguments = [
            "-F", "/dev/null", "-4", "-T", "-a", "-x",
            "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
            "-o", "ClearAllForwardings=yes", "-o", "ControlPath=none",
            "-o", "PreferredAuthentications=publickey", "-o", "IdentitiesOnly=yes",
            "-o", "IdentityAgent=none", "-o", "IdentityFile=\"\(config.identityFile)\"",
            "-o", "StrictHostKeyChecking=yes", "-o", "HostKeyAlgorithms=ssh-ed25519",
            "-o", "UpdateHostKeys=no", "-o", "VerifyHostKeyDNS=no",
            "-o", "GlobalKnownHostsFile=/dev/null", "-o", "UserKnownHostsFile=\"\(config.knownHostsFile)\"",
            "-p", String(config.port), "\(account)@\(config.host)", workerCommand
        ]
    }

    private static func privateAddress(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        let bytes = octets.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map(String.init).joined(separator: ".") == host else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 100 && (64...127).contains(bytes[1]))
    }

    static func validateLocation(_ path: String) throws {
        // In particular, exclude OpenSSH's % tokens and dollar expansions.
        guard path.hasPrefix("/"), path.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || "/-._ ".contains($0))
        }), path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".."
        }) else { throw Invalid() }
        // SSH reopens files by name. A private parent alone would still let
        // someone replace it through a writable ancestor or symlink.
        let user = getuid()
        var directory = ""
        var info = stat()
        var components = path.split(separator: "/").dropLast().map(String.init)
        #if os(macOS)
        // macOS's /var/folders and /tmp use fixed, root-owned aliases.
        // Walk their real ancestors, including /private.
        if let first = components.first, ["var", "tmp"].contains(first) {
            let alias = "/" + first
            guard lstat(alias, &info) == 0, info.st_uid == 0,
                  try FileManager.default.destinationOfSymbolicLink(atPath: alias) == "private" + alias
            else { throw Invalid() }
            components.insert("private", at: 0)
        }
        #endif
        for component in components {
            directory += "/" + component
            guard lstat(directory, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == user || info.st_uid == 0 else { throw Invalid() }
            // Sticky temporary directories protect existing user-owned children.
            if info.st_mode & 0o022 != 0 {
                guard info.st_uid == 0, info.st_mode & 0o1000 != 0,
                      directory == "/tmp" || directory == "/private/tmp" else { throw Invalid() }
            }
        }
        guard !components.isEmpty, info.st_uid == user, info.st_mode & 0o022 == 0 else { throw Invalid() }
    }

    private static func openPrivate(_ path: String) throws -> (FileHandle, stat) {
        try validateLocation(path)
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Invalid() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              [0o400, 0o600].contains(info.st_mode & 0o7777),
              (1...65536).contains(info.st_size) else { throw Invalid() }
        return (handle, info)
    }

    static func readPrivate(_ path: String) throws -> Data {
        let (handle, _) = try openPrivate(path)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: 65537), bytes.count <= 65536 else { throw Invalid() }
        return bytes
    }

    private static func validPin(_ data: Data, host: String) -> Bool {
        guard let text = String(data: data, encoding: .ascii) else { return false }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else { return false }
        let fields = lines[0].split(whereSeparator: \.isWhitespace)
        guard fields.count >= 3, fields[0] == host, fields[1] == "ssh-ed25519",
              let key = Data(base64Encoded: String(fields[2])) else { return false }
        // OpenSSH wire encoding is a length-prefixed algorithm and 32-byte key.
        let prefix = [0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32]
        return key.count == prefix.count + 32 && key.starts(with: prefix)
    }
}
