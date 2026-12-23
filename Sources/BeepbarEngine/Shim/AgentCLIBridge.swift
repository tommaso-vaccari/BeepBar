// Behind `beepbar_cli_execute` (#595): runs agent commands against one `AgentCLI`, bounds how many
// are in flight and calls each completion exactly once, `cancelled` when the engine goes first.
// It lives in this module, like the other shim types, so the tests can reach it.

import BeepbarCore
import Foundation

package final class AgentCLIBridge: @unchecked Sendable {
    /// Exit code and JSON document of one command. Called once, on a thread of its own, with no
    /// engine lock held.
    package typealias Completion = @Sendable (Int32, Data) -> Void

    /// Commands running or waiting (`--wait`) at once; the ones above it answer `busy`.
    package static let maximumInFlight = 16

    private struct Command {
        let completion: Completion
        var task: Task<Void, Never>?
    }

    private let cli: AgentCLI
    private let gate: EngineObserverGate
    private let language: @Sendable () -> AppLanguage
    private let queue = DispatchQueue(label: "BeepBar.agent-cli.callbacks", attributes: .concurrent)
    /// Guards everything below, and is never held while foreign code runs.
    private let condition = NSCondition()
    private var commands: [UInt64: Command] = [:]
    /// Completions accepted and not yet returned.
    private var outstanding = 0
    private var serial: UInt64 = 0
    private var isClosed = false

    package init(cli: AgentCLI, gate: EngineObserverGate, language: @escaping @Sendable () -> AppLanguage) {
        self.cli = cli
        self.gate = gate
        self.language = language
    }

    /// Returns at once. `false` once closed, and then `completion` is never called.
    package func execute(_ argvJSON: Data, completion: @escaping Completion) -> Bool {
        condition.lock()
        if isClosed {
            condition.unlock()
            return false
        }
        outstanding += 1
        if commands.count >= Self.maximumInFlight {
            condition.unlock()
            deliver(.failure(.busy, language: language()), to: completion)
            return true
        }
        serial += 1
        let id = serial
        // The task takes the lock to finish, so it is stored before it can be looked for. It waits
        // by suspending: a `--wait` holds no thread.
        commands[id] = Command(completion: completion, task: nil)
        commands[id]?.task = Task { [self] in
            let response = await cli.execute(argvJSON: argvJSON)
            finish(id, response)
        }
        condition.unlock()
        return true
    }

    /// Refuses new commands and answers `cancelled` to the ones in flight; their downloads and
    /// dialogs stop. With `wait` it returns only once no completion is running or still to run, so
    /// it must not be called from one. Returns the cancelled tasks, for the tests to await.
    @discardableResult
    package func close(wait: Bool) -> [Task<Void, Never>] {
        condition.lock()
        let first = !isClosed
        let used = serial > 0
        isClosed = true
        let cancelled = commands.values
        commands = [:]
        condition.unlock()
        var tasks: [Task<Void, Never>] = []
        if !cancelled.isEmpty {
            let response = AgentCLIResponse.failure(.cancelled, language: language())
            for command in cancelled {
                if let task = command.task {
                    task.cancel()
                    tasks.append(task)
                }
                deliver(response, to: command.completion)
            }
        }
        // An engine the CLI never used has nothing to stop.
        if first, used { Task { [cli] in await cli.shutdown() } }
        if wait {
            condition.lock()
            while outstanding > 0 { condition.wait() }
            condition.unlock()
        }
        return tasks
    }

    /// Whoever takes the command out of the table answers it: this, or `close`.
    private func finish(_ id: UInt64, _ response: AgentCLIResponse) {
        condition.lock()
        let command = commands.removeValue(forKey: id)
        condition.unlock()
        guard let command else { return }
        deliver(response, to: command.completion)
    }

    private func deliver(_ response: AgentCLIResponse, to completion: @escaping Completion) {
        queue.async { [self] in
            gate.runCallback { completion(response.exitCode, response.json) }
            condition.lock()
            outstanding -= 1
            condition.broadcast()
            condition.unlock()
        }
    }
}
