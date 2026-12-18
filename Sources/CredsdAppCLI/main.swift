import CredsdAppCore
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A deliberately tiny CLI: the MVP is the menu-bar app, so the command line offers only read-only
/// `doctor` first-run checks. It never signs anything in or out, never writes a file, never prints
/// account ids, and takes zero third-party dependencies.
let version = BuildInfo.version

let usage = """
credsd-app — switch AWS profiles via credsd and AWS IAM Identity Center.

The MVP lives in the menu-bar app. This command offers only first-run checks; sign-in, sign-out and
updating the account list happen in the app.

USAGE: credsd-app <subcommand>

SUBCOMMANDS:
  doctor (default)   Run first-run checks and explain the two credential tiers.

OPTIONS:
  -h, --help         Show this help.
  --version          Show the version.
"""

func emit(_ text: String) {
    FileHandle.standardOutput.write(Data((AccountMasker.maskTwelveDigitIDs(in: text) + "\n").utf8))
}

func emitError(_ text: String) {
    FileHandle.standardError.write(Data((AccountMasker.maskTwelveDigitIDs(in: text) + "\n").utf8))
}

func doctor() throws {
    // A one-shot CLI, so resolve the login-shell PATH synchronously here (never on an app's main
    // actor) before building the context, which then reads it from the cache.
    LoginShellPATH.prime()
    let context = try CredsdAppContext.live()
    for dropped in context.droppedIntegrations {
        emitError("Ignored an invalid integration in config: \(dropped)")
    }
    let credsVersion = context.backend.version()
    // show exactly which creds binary was resolved (the resolved target that is run) and the
    // version it reports.
    emit("creds path: \(context.credsPath ?? "none (no safe creds binary found)")")
    emit("creds version: \(credsVersion ?? "unknown (creds did not respond)")")
    // list every location checked, in order, and mark the one picked, so a missing
    // or shadowed creds is easy to diagnose.
    emit("creds locations checked (in order):")
    let lookup = context.credsLookup
    for (index, candidate) in lookup.candidates.enumerated() {
        let mark: String
        if index == lookup.pickedIndex { mark = "-> picked\(candidate.resolvedPath.map { $0 == candidate.path ? "" : " (resolves to \($0))" } ?? "")" }
        else if candidate.acceptable { mark = "   ok (unused)" }
        else { mark = "   rejected: \(candidate.rejection?.reason ?? "not found or unsafe")" }
        emit("  [\(candidate.source.label)] \(candidate.path) \(mark)")
    }
    if context.credsPath == nil {
        emitError("No safe creds binary found in any location above. Install credsd, or set \"credsBinaryPath\" to its full path in \(context.configURL.path).")
    }
    emit("")

    // show the opt-in file-log state and where it writes, then the exact Unified Logging commands
    // to read events. Nothing showed in `log show` before because the default log type is not
    // persisted; events are now logged at `notice`, which Apple keeps on disk.
    let fileLogPath = Diagnostics.defaultLogDirectory().appendingPathComponent("credsd-app.log").path
    emit("Diagnostic file log: " + (context.config.saveDiagnosticLog
        ? "on -> \(fileLogPath)"
        : "off (enable \"Save a diagnostic log\" in Settings to also write \(fileLogPath))"))
    emit("Read logs (Unified Logging):")
    emit("  log show --last 1h --info --predicate 'subsystem == \"\(credsdAppBundleIdentifier)\"'")
    emit("  log stream --level info --predicate 'subsystem == \"\(credsdAppBundleIdentifier)\"'")
    emit("")

    // report where the app is installed and warn if both a per-user and a system copy exist, so
    // a confusing "which one launched?" situation after an install/--system is easy to spot.
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let installReport = AppInstallLocations.report(
        userApplications: (home as NSString).appendingPathComponent("Applications"),
        systemApplications: "/Applications",
        fileExists: { FileManager.default.fileExists(atPath: $0) }
    )
    for line in installReport.lines {
        if line.hasPrefix("[warn]") { emitError(line) } else { emit(line) }
    }
    emit("")

    let report = Preflight.run(config: context.config, health: context.backend.health(),
                               credsVersionOutput: credsVersion)
    for item in report.items {
        emit("[\(item.passed ? "ok  " : "FAIL")] \(item.title): \(item.detail)")
    }
    emit("")
    emit(report.tierExplanation)

    // warn (do not fail) if a configured tier credential's declared type is known and is
    // not aws-idc-sso. Refresh roles and the sign-in device-code hint assume aws-idc-sso. The type is
    // read from credentials.toml, never from `creds list` kind (which cannot distinguish providers).
    let tierNames = context.config.managedCredentials().map(\.name)
    if !tierNames.isEmpty {
        let allowList = CredsAllowList.load(credentialNames: tierNames, credsVersionOutput: credsVersion)
        for name in tierNames {
            if let type = allowList.nonSsoType(name) {
                emitError("[warn] credential '\(name)' has type '\(type)', not aws-idc-sso. Update account list and the sign-in device-code hint assume aws-idc-sso and may not work for it.")
            }
        }
    }

    if !report.allPassed {
        emitError("Some checks failed. See the details above.")
        exit(1)
    }
}

func dispatch() -> Int32 {
    let subcommand = CommandLine.arguments.dropFirst().first
    switch subcommand {
    case nil, "doctor":
        do {
            try doctor()
        } catch {
            emitError("Error: \(AccountMasker.maskTwelveDigitIDs(in: "\(error)"))")
            return 1
        }
        return 0
    case "-h", "--help", "help":
        print(usage)
        return 0
    case "--version":
        print(version)
        return 0
    default:
        emitError("Unknown subcommand '\(subcommand ?? "")'. Run `credsd-app --help`.")
        return 2
    }
}

exit(dispatch())
