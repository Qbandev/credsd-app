import XCTest
@testable import CredsdAppCore

/// A filesystem fake implementing `CredsFileInspector` from an in-memory table. It lets one test
/// cover every documented `creds` location — including the system paths `/usr/local/bin` and
/// `/Applications`, symlinks (the pkg installs `creds` as a link into the bundle), files owned by
/// another user, writable ancestor directories, and unreadable permission bits — without touching
/// the real disk or needing root.
private final class FakeFileSystem: CredsFileInspector, @unchecked Sendable {
    struct Entry {
        var isDirectory = false
        var executable = true
        var owner: UInt32
        var group: UInt32 = 0
        var permissions: Int
        /// When false, the metadata cannot be read (modelled as unsafe: `metadata` returns nil).
        var permsReadable = true
        /// The `#!` interpreter token for a script file; nil for a native binary.
        var shebang: String? = nil
    }
    private var entries: [String: Entry] = [:]
    private var links: [String: String] = [:]

    /// A safe `creds`: a regular, executable file owned by this user, mode 0755, with safe ancestors.
    func addSafe(_ path: String) { set(path, Entry(owner: getuid(), permissions: 0o755)) }
    func add(_ path: String, _ entry: Entry) { set(path, entry) }
    /// A safe file owned by `uid`, mode 0755 (so tests can use a non-root uid on a root CI host).
    func addSafe(_ path: String, uid: UInt32) { set(path, Entry(owner: uid, permissions: 0o755)) }
    /// A safe executable *script* owned by `uid` whose first line is `#!<interpreter>`.
    func addScript(_ path: String, interpreter: String, uid: UInt32) {
        set(path, Entry(owner: uid, permissions: 0o755, shebang: interpreter))
    }

    /// A symlink `link` → `target`; the target is not created here (use `addSafe`/`add` for it, or
    /// leave it absent to model a dangling link).
    func addLink(_ link: String, to target: String) { links[link] = target }
    /// A safe symlink: the target is a safe `creds` and `link` points at it.
    func addSafeLink(_ link: String, to target: String) { addSafe(target); links[link] = target }
    /// Overrides one directory's metadata (e.g. to make an ancestor writable by another user).
    func setDirectory(_ path: String, owner: UInt32, group: UInt32 = 0, permissions: Int) {
        entries[path] = Entry(isDirectory: true, executable: false, owner: owner, group: group, permissions: permissions)
    }

    private func set(_ path: String, _ entry: Entry) {
        entries[path] = entry
        // Ancestors default to root-owned, 0755 (safe) unless a test overrides one.
        for directory in ExecutableLocator.ancestorDirectories(of: path) where entries[directory] == nil {
            entries[directory] = Entry(isDirectory: true, executable: false, owner: 0, permissions: 0o755)
        }
    }

    func resolvedPath(_ path: String) -> String? {
        if let target = links[path] { return entries[target] == nil ? nil : target }
        return entries[path] == nil ? nil : path
    }

    func isRegularExecutable(_ path: String) -> Bool {
        guard let entry = entries[path] else { return false }
        return !entry.isDirectory && entry.executable
    }

    func metadata(_ path: String) -> (owner: UInt32, group: UInt32, permissions: Int)? {
        guard let entry = entries[path], entry.permsReadable else { return nil }
        return (entry.owner, entry.group, entry.permissions)
    }

    func shebangInterpreter(_ path: String) -> String? { entries[path]?.shebang }

    /// Model a real Homebrew prefix for the `aws` rule: the listed Homebrew-managed directories
    /// are group-writable, owned by `uid`, group `admin`; a safe `brew` sits at `<prefix>/bin/brew`
    /// (unless `withBrew` is false, modelling a lookalike prefix with no real Homebrew). Any directory
    /// not listed keeps the default root-owned 0755 — so for the Intel `/usr/local` prefix, listing
    /// only its subdirs leaves `/usr/local` itself subject to the plain root rule.
    func addHomebrewPrefix(_ prefix: String, managedDirectories: [String], uid: UInt32, adminGID: UInt32, withBrew: Bool = true) {
        if withBrew { addSafe(prefix + "/bin/brew", uid: uid) }
        for directory in managedDirectories {
            setDirectory(directory, owner: uid, group: adminGID, permissions: 0o775)
        }
    }
}

/// `creds` is resolved across every location upstream credsd v0.3.0 documents for the
/// client, in a fixed priority order, and only a safe binary (regular, executable, owned by the user
/// or root, not group/world-writable) is accepted.
final class ExecutableLocatorTests: XCTestCase {
    private let home = "/Users/tester"
    private let configured = "/opt/custom/creds"
    private let pathDir = "/opt/shellbin"

    private func path(for source: ExecutableLocator.CredsSource) -> String {
        switch source {
        case .userSetting: return configured
        case .loginShellPATH: return pathDir + "/creds"
        case .perUserPkgBin: return home + "/.local/bin/creds"
        case .systemPkgBin: return "/usr/local/bin/creds"
        case .perUserAppBundle: return home + "/Applications/Credsd.app/Contents/Resources/creds"
        case .systemAppBundle: return "/Applications/Credsd.app/Contents/Resources/creds"
        }
    }

    private func lookup(_ fs: FakeFileSystem) -> ExecutableLocator.CredsLookup {
        ExecutableLocator.lookupCreds(configuredPath: configured, loginShellPATH: [pathDir], home: home, inspector: fs)
    }

    /// The `doctor` labels must name where to configure the path — the `credsBinaryPath` key in
    /// config.json, not a (non-existent) Settings field — and every source must have a label.
    func testDoctorLabelsNameCredsBinaryPathNotSettings() {
        for source in ExecutableLocator.CredsSource.allCases {
            XCTAssertFalse(source.label.isEmpty, "\(source) must have a doctor label")
            XCTAssertFalse(source.label.contains("Settings"), "\(source) label must not mention a Settings field")
        }
        XCTAssertTrue(ExecutableLocator.CredsSource.userSetting.label.contains("credsBinaryPath"),
                      "the configured-path label must name the credsBinaryPath key")
    }

    func testLookupCoversEachDocumentedLocationAndRejectsUnsafe() {
        // 1. Each documented location resolves when it is the only safe binary present.
        for source in ExecutableLocator.CredsSource.allCases {
            let fs = FakeFileSystem()
            fs.addSafe(path(for: source))
            let result = lookup(fs)
            XCTAssertEqual(result.picked?.source, source, "\(source) should be picked when it is the only binary")
            XCTAssertEqual(result.path, path(for: source))
            // doctor needs the full ordered list regardless of which was picked.
            XCTAssertEqual(result.candidates.count, ExecutableLocator.CredsSource.allCases.count)
        }

        // 2. Priority order: a higher-priority location always wins over a lower one present too.
        let orderPairs: [(higher: ExecutableLocator.CredsSource, lower: ExecutableLocator.CredsSource)] = [
            (.userSetting, .loginShellPATH),
            (.loginShellPATH, .perUserPkgBin),
            (.perUserPkgBin, .systemPkgBin),
            (.systemPkgBin, .perUserAppBundle),
            (.perUserAppBundle, .systemAppBundle),
        ]
        for pair in orderPairs {
            let fs = FakeFileSystem()
            fs.addSafe(path(for: pair.higher))
            fs.addSafe(path(for: pair.lower))
            XCTAssertEqual(lookup(fs).picked?.source, pair.higher,
                           "\(pair.higher) should win over \(pair.lower)")
        }

        // 3. Unsafe binaries at the picked location are rejected (pick falls through to nothing here).
        let unsafe: [(name: String, entry: FakeFileSystem.Entry)] = [
            ("a directory", .init(isDirectory: true, owner: getuid(), permissions: 0o755)),
            ("a non-executable file", .init(executable: false, owner: getuid(), permissions: 0o644)),
            ("group-writable", .init(owner: getuid(), permissions: 0o775)),
            ("world-writable", .init(owner: getuid(), permissions: 0o757)),
            ("owned by another user", .init(owner: getuid() &+ 4242, permissions: 0o755)),
            ("unreadable permission bits", .init(owner: getuid(), permissions: 0o755, permsReadable: false)),
        ]
        let target = "/usr/local/bin/creds"
        for unsafeCase in unsafe {
            let fs = FakeFileSystem()
            fs.add(target, unsafeCase.entry)
            XCTAssertNil(ExecutableLocator.acceptableExecutablePath(target, inspector: fs), "\(unsafeCase.name) must be rejected")
            XCTAssertNil(lookup(fs).path, "an unsafe binary at \(target) must not be picked")
        }

        // 4. A missing file, and root-owned and user-owned safe files, behave as expected.
        let empty = FakeFileSystem()
        XCTAssertNil(ExecutableLocator.acceptableExecutablePath(target, inspector: empty), "a missing file is rejected")
        let rootOwned = FakeFileSystem()
        rootOwned.add(target, .init(owner: 0, permissions: 0o755))
        XCTAssertNotNil(ExecutableLocator.acceptableExecutablePath(target, inspector: rootOwned), "a root-owned 0755 binary is accepted")
        let userOwned = FakeFileSystem()
        userOwned.addSafe(target)
        XCTAssertNotNil(ExecutableLocator.acceptableExecutablePath(target, inspector: userOwned), "a user-owned 0755 binary is accepted")
    }

    /// symlinks are followed to the final target, and the *resolved target* (not the link) is
    /// what is vetted and returned to run — closing the symlink-swap TOCTOU.
    func testSymlinkIsResolvedToItsVettedTarget() {
        let link = home + "/.local/bin/creds"       // the per-user pkg installs creds as a symlink
        let safeTarget = home + "/Applications/Credsd.app/Contents/Resources/creds"

        // A safe link → safe target: accepted, and the RESOLVED target is what runs.
        let safe = FakeFileSystem()
        safe.addSafeLink(link, to: safeTarget)
        XCTAssertEqual(ExecutableLocator.acceptableExecutablePath(link, inspector: safe), safeTarget,
                       "a safe link must resolve to and run its target, not the link path")

        // A link whose target sits in a world-writable directory: rejected.
        let writableDir = FakeFileSystem()
        writableDir.addSafeLink(link, to: safeTarget)
        writableDir.setDirectory(safeTarget.replacingOccurrences(of: "/creds", with: ""), owner: getuid(), permissions: 0o777)
        XCTAssertNil(ExecutableLocator.acceptableExecutablePath(link, inspector: writableDir),
                     "a target inside a writable directory must be rejected")

        // A dangling link (target absent): rejected.
        let dangling = FakeFileSystem()
        dangling.addLink(link, to: safeTarget)
        XCTAssertNil(ExecutableLocator.acceptableExecutablePath(link, inspector: dangling), "a dangling link must be rejected")
    }

    /// + every ancestor directory up to `/` is vetted. A group-writable ancestor is
    /// accepted ONLY when it is root-owned AND its group is `admin` (gid 80), matching upstream
    /// `install.rs` `ancestor_trusted`; any other group-writable directory is unsafe.
    func testAncestorDirectoryChainIsChecked() {
        let target = "/usr/local/bin/creds"
        let admin = ExecutableLocator.adminGroupGID

        let cases: [(name: String, dir: String, owner: UInt32, group: UInt32, mode: Int, accepted: Bool)] = [
            ("owned by another user", "/usr/local", getuid() &+ 4242, 0, 0o755, false),
            ("world-writable", "/usr/local/bin", 0, admin, 0o777, false),
            ("root-owned + admin group + group-writable (the one exception)", "/usr/local", 0, admin, 0o775, true),
            ("root-owned + NON-admin group + group-writable", "/usr/local", 0, admin &+ 1, 0o775, false),
            ("user-owned + group-writable (not root)", "/usr/local", getuid(), getuid(), 0o775, false),
        ]
        for c in cases {
            let fs = FakeFileSystem()
            fs.addSafe(target)
            fs.setDirectory(c.dir, owner: c.owner, group: c.group, permissions: c.mode)
            XCTAssertEqual(ExecutableLocator.acceptableExecutablePath(target, inspector: fs) != nil, c.accepted, c.name)
        }
    }

    /// a relative PATH entry is dropped — a `creds` resolved relative to the working directory is
    /// never trustworthy.
    func testRelativePathEntriesAreDropped() {
        let fs = FakeFileSystem()
        fs.addSafe("relbin/creds")   // would only ever match a relative loginShellPATH entry
        let result = ExecutableLocator.lookupCreds(configuredPath: nil, loginShellPATH: ["relbin", ".", "../x"], home: home, inspector: fs)
        XCTAssertFalse(result.candidates.contains { $0.source == .loginShellPATH }, "relative PATH dirs must not become candidates")
        XCTAssertNil(result.path)
    }

    /// a configured creds path must be absolute. A relative one is rejected (never made a
    /// candidate); an absolute one still goes through the full target + directory-chain checks.
    func testConfiguredCredsPathMustBeAbsolute() {
        let relativeFS = FakeFileSystem()
        relativeFS.addSafe("creds")   // a file that only a relative configured path could match
        let relative = ExecutableLocator.lookupCreds(configuredPath: "creds", loginShellPATH: [], home: home, inspector: relativeFS)
        XCTAssertFalse(relative.candidates.contains { $0.source == .userSetting }, "a relative configured path must be rejected")
        XCTAssertNil(relative.path)

        let absoluteFS = FakeFileSystem()
        absoluteFS.addSafe(configured)   // the absolute configured path
        let absolute = ExecutableLocator.lookupCreds(configuredPath: configured, loginShellPATH: [], home: home, inspector: absoluteFS)
        XCTAssertEqual(absolute.picked?.source, .userSetting)
        XCTAssertEqual(absolute.path, configured, "an absolute configured path still passes the full checks")
    }

    /// `aws` is resolved through the same safety checks as `creds`. A relative configured path
    /// is never a candidate; a user-owned safe binary is accepted; an ancestor owned by another user
    /// is rejected; a root-owned pkg symlink resolves to and returns its vetted target; nothing safe
    /// anywhere fails closed (nil).
    func testLocateAwsVetsEveryCandidateLikeCreds() {
        // A relative configured path is dropped; the search path is still used.
        let relative = FakeFileSystem()
        relative.addSafe("/usr/local/bin/aws")
        XCTAssertEqual(ExecutableLocator.lookupAws(configuredPath: "bin/aws", loginShellPATH: [], inspector: relative).path,
                       "/usr/local/bin/aws", "a relative configured path is dropped, search path still used")

        // An absolute configured path wins and is vetted.
        let configuredFS = FakeFileSystem()
        configuredFS.addSafe("/opt/custom/aws")
        XCTAssertEqual(ExecutableLocator.lookupAws(configuredPath: "/opt/custom/aws", loginShellPATH: [], inspector: configuredFS).path,
                       "/opt/custom/aws")

        // A user-owned directory holding a safe aws is accepted.
        let userOwnedDir = FakeFileSystem()
        userOwnedDir.addSafe("/opt/homebrew/bin/aws")
        userOwnedDir.setDirectory("/opt/homebrew/bin", owner: getuid(), permissions: 0o755)
        XCTAssertEqual(ExecutableLocator.lookupAws(configuredPath: nil, loginShellPATH: [], inspector: userOwnedDir).path,
                       "/opt/homebrew/bin/aws", "aws in a user-owned directory is accepted")

        // Another user's /opt/homebrew ancestor is unsafe → that candidate is rejected (fail closed).
        let foreignDir = FakeFileSystem()
        foreignDir.addSafe("/opt/homebrew/bin/aws")
        foreignDir.setDirectory("/opt/homebrew", owner: getuid() &+ 4242, permissions: 0o755)
        XCTAssertNil(ExecutableLocator.lookupAws(configuredPath: nil, loginShellPATH: [], inspector: foreignDir).path,
                     "aws under a directory owned by another user must be rejected")

        // A root-owned pkg symlink resolves to and returns its vetted target, not the link.
        let linked = FakeFileSystem()
        linked.addSafeLink("/usr/local/bin/aws", to: "/usr/local/aws-cli/aws")
        XCTAssertEqual(ExecutableLocator.lookupAws(configuredPath: nil, loginShellPATH: [], inspector: linked).path,
                       "/usr/local/aws-cli/aws", "a safe symlink resolves to its vetted target")

        // Nothing safe anywhere → nil (fail closed).
        XCTAssertNil(ExecutableLocator.lookupAws(configuredPath: nil, loginShellPATH: [], inspector: FakeFileSystem()).path)
    }

    // a non-root uid distinct from root (0), so a Homebrew directory "owned by the current user"
    // is not confused with a root-owned one — important on the Linux CI host, where getuid() is 0.
    private let awsUID: UInt32 = 501
    private var admin: UInt32 { ExecutableLocator.adminGroupGID }

    private func assertAwsRejected(_ outcome: PathAcceptance, _ expected: PathRejection, _ message: String) {
        XCTAssertEqual(outcome.rejection, expected, message)
    }

    private func assertInterpreterRejected(_ outcome: PathAcceptance, _ message: String) {
        if case .interpreterRejected = outcome.rejection { return }
        XCTFail("\(message): expected .interpreterRejected, got \(String(describing: outcome.rejection))")
    }

    /// the `aws` rule must work out of the box for the official pkg, Homebrew Apple Silicon and
    /// Homebrew Intel, and reject every unsafe shape with the exact reason `doctor`/the panel prints.
    /// One table, one fake inspector per case.
    func testAwsRuleAcceptsRealInstallsAndRejectsUnsafeShapes() {
        // 1. Official AWS CLI pkg: /usr/local/bin/aws → /usr/local/aws-cli/aws, all root-owned.
        let official = FakeFileSystem()
        official.add("/usr/local/aws-cli/aws", .init(owner: 0, permissions: 0o755))
        official.addLink("/usr/local/bin/aws", to: "/usr/local/aws-cli/aws")
        XCTAssertEqual(ExecutableLocator.acceptableAwsPath("/usr/local/bin/aws", inspector: official, uid: awsUID).resolvedPath,
                       "/usr/local/aws-cli/aws", "official pkg must be accepted and resolve to its vetted target")

        // 2. Homebrew Apple Silicon: a Python-script aws under a group-writable /opt/homebrew owned by
        //    the user with group admin, with a real brew and an absolute Homebrew python interpreter.
        let appleSilicon = FakeFileSystem()
        appleSilicon.addScript("/opt/homebrew/bin/aws", interpreter: "/opt/homebrew/opt/python/bin/python3", uid: awsUID)
        appleSilicon.addSafe("/opt/homebrew/opt/python/bin/python3", uid: awsUID)
        appleSilicon.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin)
        XCTAssertEqual(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: appleSilicon, uid: awsUID).resolvedPath,
                       "/opt/homebrew/bin/aws", "Homebrew Apple Silicon must be accepted")

        // 3. Homebrew Intel: /usr/local/bin/aws → a script under /usr/local/Cellar; /usr/local itself
        //    stays root-owned (only its Homebrew-managed subdirs are group-writable).
        let intel = FakeFileSystem()
        let intelTarget = "/usr/local/Cellar/awscli/2/libexec/bin/aws"
        intel.addScript(intelTarget, interpreter: "/usr/local/Cellar/awscli/2/libexec/bin/python3", uid: awsUID)
        intel.addSafe("/usr/local/Cellar/awscli/2/libexec/bin/python3", uid: awsUID)
        intel.addLink("/usr/local/bin/aws", to: intelTarget)
        intel.addHomebrewPrefix("/usr/local", managedDirectories: ["/usr/local/bin", "/usr/local/Cellar"], uid: awsUID, adminGID: admin)
        XCTAssertEqual(ExecutableLocator.acceptableAwsPath("/usr/local/bin/aws", inspector: intel, uid: awsUID).resolvedPath,
                       intelTarget, "Homebrew Intel must be accepted and resolve to its Cellar target")

        // 4. A user-owned, group-admin, group-writable directory OUTSIDE any Homebrew prefix: rejected.
        let notPrefix = FakeFileSystem()
        notPrefix.addSafe("/opt/custom/bin/aws", uid: awsUID)
        notPrefix.setDirectory("/opt/custom/bin", owner: awsUID, group: admin, permissions: 0o775)
        assertAwsRejected(ExecutableLocator.acceptableAwsPath("/opt/custom/bin/aws", inspector: notPrefix, uid: awsUID),
                          .notAHomebrewPrefix("/opt/custom/bin"), "a group-writable dir outside a Homebrew prefix must be rejected")

        // 5. A Homebrew-shaped prefix with NO brew: not really Homebrew → rejected.
        let noBrew = FakeFileSystem()
        noBrew.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        noBrew.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin, withBrew: false)
        assertAwsRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: noBrew, uid: awsUID),
                          .notAHomebrewPrefix("/opt/homebrew/bin"), "a prefix without brew must be rejected")

        // 6. An ancestor owned by another user: rejected.
        let foreign = FakeFileSystem()
        foreign.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        foreign.setDirectory("/opt/homebrew", owner: awsUID &+ 4242, group: 0, permissions: 0o755)
        assertAwsRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: foreign, uid: awsUID),
                          .directoryOwner("/opt/homebrew"), "an ancestor owned by another user must be rejected")

        // 7. A world-writable ancestor: never acceptable.
        let worldWritable = FakeFileSystem()
        worldWritable.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        worldWritable.setDirectory("/opt/homebrew/bin", owner: awsUID, group: admin, permissions: 0o777)
        assertAwsRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: worldWritable, uid: awsUID),
                          .directoryWorldWritable("/opt/homebrew/bin"), "a world-writable ancestor must be rejected")

        // 8. A group-writable ancestor whose group is NOT admin: rejected.
        let nonAdmin = FakeFileSystem()
        nonAdmin.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        nonAdmin.setDirectory("/opt/homebrew/bin", owner: awsUID, group: admin &+ 1, permissions: 0o775)
        assertAwsRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: nonAdmin, uid: awsUID),
                          .directoryGroupWritableNotAdmin("/opt/homebrew/bin"), "a non-admin group-writable ancestor must be rejected")

        // 9. A script whose interpreter sits outside the rule (its dir owned by another user): rejected.
        let badInterpreter = FakeFileSystem()
        badInterpreter.addScript("/opt/homebrew/bin/aws", interpreter: "/opt/evil/python", uid: awsUID)
        badInterpreter.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin)
        badInterpreter.addSafe("/opt/evil/python", uid: awsUID)
        badInterpreter.setDirectory("/opt/evil", owner: awsUID &+ 4242, group: 0, permissions: 0o755)
        assertInterpreterRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: badInterpreter, uid: awsUID),
                                  "a script whose interpreter is outside the rule must be rejected")

        // 10. An /usr/bin/env-style shebang defers to an unvetted PATH: rejected.
        let envShebang = FakeFileSystem()
        envShebang.addScript("/opt/homebrew/bin/aws", interpreter: "/usr/bin/env", uid: awsUID)
        envShebang.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin)
        assertInterpreterRejected(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: envShebang, uid: awsUID),
                                  "an /usr/bin/env-style shebang must be rejected")
    }

    /// regression: the `creds` rule must STILL reject the Homebrew chain (credsd v0.3.0 ships no
    /// Homebrew formula, and the creds rule mirrors upstream exactly), even though the `aws` rule
    /// accepts the same kind of chain.
    func testCredsStillRejectsHomebrewChainThatAwsAccepts() {
        let fs = FakeFileSystem()
        fs.addSafe("/opt/homebrew/bin/creds", uid: awsUID)
        fs.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        fs.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin)
        XCTAssertNil(ExecutableLocator.acceptableExecutablePath("/opt/homebrew/bin/creds", inspector: fs, uid: awsUID),
                     "the creds rule must reject a group-writable Homebrew ancestor")
        XCTAssertEqual(ExecutableLocator.acceptableAwsPath("/opt/homebrew/bin/aws", inspector: fs, uid: awsUID).resolvedPath,
                       "/opt/homebrew/bin/aws", "the aws rule accepts the same Homebrew chain")
    }

    /// `lookupAws` lists every candidate in search order with per-candidate reasons, and picks the
    /// first acceptable one. Here /usr/local/bin/aws is missing and /opt/homebrew/bin/aws is a valid
    /// Homebrew install, so Homebrew Apple Silicon is picked and the official-pkg slot reports missing.
    func testLookupAwsReportsEveryCandidateWithReasons() {
        let fs = FakeFileSystem()
        fs.addSafe("/opt/homebrew/bin/aws", uid: awsUID)
        fs.addHomebrewPrefix("/opt/homebrew", managedDirectories: ["/opt/homebrew", "/opt/homebrew/bin"], uid: awsUID, adminGID: admin)
        let lookup = ExecutableLocator.lookupAws(configuredPath: nil, loginShellPATH: [], inspector: fs, uid: awsUID)
        XCTAssertEqual(lookup.picked?.source, .homebrewAppleSilicon)
        XCTAssertEqual(lookup.path, "/opt/homebrew/bin/aws")
        let official = lookup.candidates.first { $0.source == .officialPkgOrHomebrewIntel }
        XCTAssertEqual(official?.rejection, .missing, "the missing official-pkg candidate reports why")
        XCTAssertFalse(ExecutableLocator.AwsSource.configured.label.contains("Settings"))
        XCTAssertTrue(ExecutableLocator.AwsSource.configured.label.contains("awsBinaryPath"))
        for source in ExecutableLocator.AwsSource.allCases {
            XCTAssertFalse(source.label.isEmpty, "\(source) must have a doctor label")
        }
    }

    /// `creds` AND `aws` are resolved only through the safe locator — the loose generic
    /// `locate()` is gone, and the old unchecked `/usr/local/bin/creds` fallback is gone. This source
    /// scan is the standing guard that no future edit reintroduces a bypass of the vetting.
    func testEveryCredsInvocationRoutesThroughTheSafeLocator() throws {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = (FileManager.default.enumerator(at: sourcesDir, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }) ?? []
        XCTAssertFalse(files.isEmpty, "expected to find Swift sources to scan")
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let name = file.lastPathComponent
            XCTAssertFalse(text.contains("locate(\"creds\""),
                           "\(name) must resolve creds via the safe locator (locateCreds), not locate()")
            // the loose generic `locate()` is gone; no executable may be resolved through it.
            XCTAssertFalse(text.contains("ExecutableLocator.locate("),
                           "\(name) must resolve executables via the safe locator, not the loose locate()")
            // The vetted candidate list inside the locator is the only place this literal may appear.
            if name != "CommandRunner.swift" {
                XCTAssertFalse(text.contains("/usr/local/bin/creds"),
                               "\(name) must not hardcode an unchecked creds path")
            }
        }
    }
}
