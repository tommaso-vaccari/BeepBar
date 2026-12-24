// Behind `beepbar_host_set_enrolment` and `beepbar_enrolment_answer` (#595, #602): tells the host which
// enrolment the user has to confirm now, and brings the answer back. Contract: docs/windows-c-api.md,
// "Confirming an enrolment".

import BeepbarCore
import Foundation

package final class HostedEnrolment: @unchecked Sendable {
    /// The document of the request to show, nil when there is none.
    package typealias Changed = @Sendable (String?) -> Void
    package typealias OpenPage = @Sendable (String) -> Bool

    private struct Host {
        let changed: Changed
        let openPage: OpenPage
    }

    /// The host's callbacks run here one at a time, so whoever waits for it knows that none is running.
    private let queue = DispatchQueue(label: "BeepBar.agent-enrolment.callbacks")
    /// Guards everything below, and is never held while foreign code runs.
    private let lock = NSLock()
    /// Weak: the CLI holds this object, and the leased settings.
    private weak var cli: AgentCLI?
    private var host: Host?
    /// What the host was last told to show.
    private var shown: UUID?
    /// The first answer counts: the tasks of two could reach the CLI in any order, and a refusal
    /// must never lose to a later confirmation.
    private var answered: UUID?
    /// One reader at a time, and it reads again while something changed: the host never gets an
    /// older state after a newer one.
    private var isReading = false
    private var isStale = false

    /// Runs an answer. Only a test changes it, to choose the order they arrive in.
    private let start: @Sendable (@escaping @Sendable () async -> Void) -> Void

    package init(start: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void = { answer in Task { await answer() } }) {
        self.start = start
    }

    package func serve(_ cli: AgentCLI) { lock.withLock { self.cli = cli } }

    package var isAttached: Bool { lock.withLock { host != nil } }

    /// Replaces the host. Returns when no callback of the one before is running or still to come, so
    /// neither this nor `detach` may be called from a callback.
    package func attach(changed: @escaping Changed, openPage: @escaping OpenPage) {
        replace(with: Host(changed: changed, openPage: openPage))
        refresh()
    }

    package func detach() { replace(with: nil) }

    private func replace(with new: Host?) {
        queue.sync {
            lock.withLock {
                host = new
                shown = nil
            }
        }
    }

    /// The pending request may have changed.
    package func refresh() {
        lock.withLock {
            guard host != nil, let cli else { return }
            isStale = true
            guard !isReading else { return }
            isReading = true
            Task { await self.read(cli) }
        }
    }

    /// The settings changed: "Allow agents" off or an expired sign-in ends a request. Another account
    /// or site ends it in the CLI (`accountChanged`). Nothing to do while the host shows none.
    package func recheck() {
        if lock.withLock({ shown != nil || isReading }) { refresh() }
    }

    private func read(_ cli: AgentCLI) async {
        while takeStale() {
            let pending = await cli.pendingEnrolment()
            await withCheckedContinuation { continuation in
                queue.async {
                    self.deliver(pending)
                    continuation.resume()
                }
            }
        }
    }

    private func takeStale() -> Bool {
        lock.withLock {
            defer { isStale = false }
            if !isStale { isReading = false }
            return isStale
        }
    }

    private func deliver(_ pending: AgentCLIPendingEnrolment?) {
        let (changed, next) = lock.withLock { () -> (Changed?, AgentCLIPendingEnrolment?) in
            // One already answered may still be pending until the CLI has heard.
            let next = pending?.id == answered ? nil : pending
            guard let host, next?.id != shown else { return (nil, nil) }
            shown = next?.id
            return (host.changed, next)
        }
        changed?(next.map(Self.document))
    }

    /// Counts only for the request the host was told to show, and only once. `key` goes to the CLI
    /// for this one request and nowhere else.
    package func answer(_ id: UUID, confirmed: Bool, key: String?) {
        let cli = lock.withLock { () -> AgentCLI? in
            guard shown == id, answered != id else { return nil }
            answered = id
            return self.cli
        }
        guard let cli else { return }
        start {
            if confirmed { await cli.confirmEnrolment(id, key: key) } else { await cli.denyEnrolment(id) }
        }
        // The dialog is over now, not when the site has answered.
        refresh()
    }

    /// `false` without a host.
    package func openPage(_ url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let host = self.lock.withLock { self.host }
                continuation.resume(returning: host?.openPage(url.absoluteString) ?? false)
            }
        }
    }

    private struct Document: Encodable {
        let id, siteName, siteArea, courseId, courseName: String
        let teachers: [String]
        let keyRequired, onSite: Bool
    }

    private static func document(_ request: AgentCLIPendingEnrolment) -> String {
        let site = MoodleSite.site(id: request.siteID)
        return HostedCookie.encode(Document(
            id: request.id.uuidString, siteName: site.platformName, siteArea: site.displayName,
            courseId: String(request.courseID), courseName: request.courseName, teachers: request.teachers,
            keyRequired: request.keyRequired, onSite: request.onSite))
    }
}
