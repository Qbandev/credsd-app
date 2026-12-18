import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Which credsd socket the app dials. It matches what the `creds` child resolves: the app does not
/// forward `CREDSD_SOCKET` or any data-dir override to `creds` (`SystemCommandRunner.minimalEnvironment`),
/// so it ignores them here too. Both then always reach the same daemon: the user-install socket when
/// that path is a socket, otherwise the system socket.
/// Ref: https://github.com/aws/credential-daemon tag v0.4.0 — `docs/reference/api.md` "Socket paths",
/// `platform.rs` `client_socket_path` (`is_socket`, not merely "exists").
public enum CredsdSocketPath {
    #if os(macOS)
    public static let systemSocket = "/var/run/credsd/credsd.sock"
    #else
    public static let systemSocket = "/run/credsd/credsd.sock"
    #endif

    public static func userSocket(home: String) -> String {
        #if os(macOS)
        return home + "/Library/Application Support/credsd/credsd.sock"
        #else
        return home + "/.local/share/credsd/credsd.sock"
        #endif
    }

    /// The user socket when `isSocket` says that path is one, else the system socket. `home` is `$HOME`
    /// like upstream's `user_data_dir` and the `creds` child, so an overridden `HOME` moves both together.
    public static func resolve(
        home: String = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path,
        isSocket: (String) -> Bool = CredsdSocketPath.isSocketFile
    ) -> String {
        let user = userSocket(home: home)
        return isSocket(user) ? user : systemSocket
    }

    /// True only for a socket file (a followed symlink included), like upstream's `file_type().is_socket()`.
    public static func isSocketFile(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFSOCK
    }
}
