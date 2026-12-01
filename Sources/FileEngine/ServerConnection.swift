import Foundation
import NetFS
import Synchronization

/// Connect to Server: turns a typed address into a server URL, keeps the recent ones, and mounts shares
/// with NetFS. Shares mount under /Volumes. The system asks for credentials when the server needs them
/// (offering the Keychain), and for the shares to mount when the URL names none.
enum ServerConnection {
    /// How many recent servers Connect to Server lists.
    static let recentCapacity = 10

    /// The server URL for a typed address: "smb://server/share" (any scheme NetFS mounts: smb, nfs, afp,
    /// http(s) for WebDAV…), or without a scheme "server/share", taken as SMB. Nil without a server.
    static func url(from address: String) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address.contains("://") ? address : "smb://" + address),
              url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// `recents` (URL strings, most recent first) with `url` first, once, and at most `recentCapacity`
    /// entries. A password typed into the URL is dropped: recents are saved in plain text.
    static func recording(_ url: URL, in recents: [String]) -> [String] {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.password = nil
        let entry = components?.string ?? url.absoluteString
        return Array(([entry] + recents.filter { $0 != entry }).prefix(recentCapacity))
    }

    /// A failed mount, with NetFS's status: a POSIX error or one of NetFS's own (negative) codes.
    struct MountError: LocalizedError, Equatable {
        let status: Int32

        /// The user dismissed the sign-in or share picker.
        var isCancellation: Bool { status == ECANCELED || status == userCanceledErr }

        var errorDescription: String? {
            switch status {
            case ENETFSNOSHARESAVAIL, -6003: "The server has no shares you can connect to."
            case ENETFSACCOUNTRESTRICTED: "Your account isn’t allowed to connect to this server."
            case ENETFSNOAUTHMECHSUPP, ENETFSNOPROTOVERSSUPP: "The server doesn’t support a compatible sign-in method or protocol version."
            case 1...: String(cString: strerror(status)) + "."
            default: "The connection failed (error \(status))."
            }
        }
    }

    /// Mounts `url` and returns its mount point (the first one, if the user picked several shares); for a
    /// share that's already mounted, its current mount point. Throws `MountError`.
    static func mount(_ url: URL) async throws -> URL {
        let result: Result<[String], MountError> = await withCheckedContinuation { continuation in
            // NetFS may report a failure both by returning it and through the callback: resume once.
            let isResumed = Mutex(false)
            let finish: @Sendable (Result<[String], MountError>) -> Void = { result in
                if !isResumed.withLock({ defer { $0 = true }; return $0 }) { continuation.resume(returning: result) }
            }
            var request: AsyncRequestID?
            // kNAUIOptionKey: kNAUIOptionAllowUI (C string macros, not imported into Swift).
            let openOptions: NSMutableDictionary = ["UIOption": "AllowUI"]
            let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil, openOptions, nil, &request, .global()) { status, _, mountpoints in
                finish(status == 0 ? .success(mountpoints as? [String] ?? []) : .failure(MountError(status: status)))
            }
            if status != 0 { finish(.failure(MountError(status: status))) }
        }
        switch result {
        case .success(let mountpoints):
            if let first = mountpoints.first { return URL(filePath: first, directoryHint: .isDirectory) }
        case .failure(let error) where error.status == EEXIST:
            break
        case .failure(let error):
            throw error
        }
        guard let mounted = mountedVolume(for: url) else { throw MountError(status: EEXIST) }
        return mounted
    }

    /// The mount point of the mounted share `url` names, matched on the URL it was mounted from.
    private static func mountedVolume(for url: URL) -> URL? {
        let key = URLResourceKey.volumeURLForRemountingKey
        return FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [key], options: [])?.first { volume in
            (try? volume.resourceValues(forKeys: [key]).volumeURLForRemounting).map { isSameShare($0, url) } ?? false
        }
    }

    /// Same scheme, server and share path, ignoring case (SMB names are case-insensitive), credentials and
    /// trailing slashes.
    static func isSameShare(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> [String?] {
            [url.scheme, url.host(), url.path(percentEncoded: false).trimmingCharacters(in: ["/"])].map { $0?.lowercased() }
        }
        return key(a) == key(b)
    }
}
