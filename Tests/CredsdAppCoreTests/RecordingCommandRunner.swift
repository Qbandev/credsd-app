import Foundation
@testable import CredsdAppCore

/// A recording, in-memory CommandRunner used by tests. No mock framework: this is a real type
/// that records invocations and returns canned results, optionally failing a chosen command.
final class RecordingCommandRunner: CommandRunner, @unchecked Sendable {
    struct Stub {
        let match: (CommandSpec) -> Bool
        let result: CommandResult
    }

    private(set) var invocations: [CommandSpec] = []
    private var stubs: [Stub] = []
    private var throwingMatchers: [(CommandSpec) -> Bool] = []
    private let lock = NSLock()

    var defaultResult = CommandResult(standardOutput: "", standardError: "", exitCode: 0)

    func stub(when match: @escaping (CommandSpec) -> Bool, result: CommandResult) {
        stubs.append(Stub(match: match, result: result))
    }

    /// Convenience: match when the arguments contain the given subsequence of tokens in order.
    func stub(argumentsContain tokens: [String], result: CommandResult) {
        stub(when: { spec in RecordingCommandRunner.contains(spec.arguments, tokens) }, result: result)
    }

    /// Makes a matching command THROW (modelling a timeout or runner error), so a caller's error
    /// path can be exercised without a mock framework.
    func stubThrow(argumentsContain tokens: [String]) {
        throwingMatchers.append { RecordingCommandRunner.contains($0.arguments, tokens) }
    }

    func run(_ spec: CommandSpec) throws -> CommandResult {
        lock.lock()
        invocations.append(spec)
        lock.unlock()
        for matcher in throwingMatchers where matcher(spec) {
            throw CommandRunnerError.timedOut(1)
        }
        for stub in stubs where stub.match(spec) {
            return stub.result
        }
        return defaultResult
    }

    func didRun(argumentsContain tokens: [String]) -> Bool {
        invocations.contains { RecordingCommandRunner.contains($0.arguments, tokens) }
    }

    static func contains(_ arguments: [String], _ tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        var tokenIndex = 0
        for arg in arguments where arg == tokens[tokenIndex] {
            tokenIndex += 1
            if tokenIndex == tokens.count { return true }
        }
        return false
    }
}

extension CommandResult {
    static func success(_ stdout: String) -> CommandResult {
        CommandResult(standardOutput: stdout, standardError: "", exitCode: 0)
    }

    static func failure(_ stderr: String) -> CommandResult {
        CommandResult(standardOutput: "", standardError: stderr, exitCode: 1)
    }
}
