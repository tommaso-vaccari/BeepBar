import AppKit
import WebKit

// The live check of the Recordings feature against Polimi's real sign-on and archive, run by a
// person with their own Polimi account (see scripts/probes/recman-probe.sh). It drives the very
// `RecmanWebSession` the app uses, compiled together with Core's Recordings folder, so what it
// shows is what BeepBar would do. Unit tests can't cover this part: it depends on Polimi's pages.
//
// What it prints is meant to be pasted into a conversation or an issue: addresses are reduced to
// host and path (no query strings: they carry sign-on tickets), cookies are listed by name and
// domain only, and recordings are counted, never listed.
//
//   cold <state> [code year]   sign in by hand, save the session in <state>, then list a course
//   warm <state> [code year]   restore the session from <state> in a new process and get back in
//                              without the user, as BeepBar does after a relaunch
//   play <state> code year [n] restore the session, find the n-th newest recording's Webex player
//                              (default the newest) and investigate it (see webex.swift)
//   lab <state> code year [n]  unattended, no window, nothing typed: the uuid without a web view,
//                              the stream API's cookie needs, and what a later Webex login asks
//                              (see lab.swift)
//   webeep <state> [code year]  sign in to WeBeep in a window, then check whether the cookies it
//                              left reach the archive with no new sign-in (see webeep.swift)
//   sync <state> code year [code year ...] [--dry-run]
//                              one background refresh as the app does it, measured; numbers only
//                              (see sync.swift)

@MainActor func say(_ line: String) {
    print(line)
    fflush(stdout)
}

@MainActor func elapsed(since start: ContinuousClock.Instant) -> String {
    let duration = ContinuousClock.now - start
    return String(format: "%.1f s", Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
}

/// Counts what a page shows around the results, so the probe can confirm (or correct) what
/// `RecmanScripts.resultsPage` assumes about the total, the pager and the empty state. Short
/// snippets only.
let diagnostics = #"""
(() => {
  const clean = t => (t || '').trim().replace(/\s+/g, ' ');
  const text = document.body ? document.body.innerText : '';
  const around = re => { const m = text.match(re); return m ? clean(text.slice(Math.max(0, m.index - 30), m.index + 40)) : null; };
  const pager = Array.from(document.querySelectorAll('a, button, input[type=submit], input[type=button]'))
    .map(e => clean(e.innerText || e.value))
    .filter(t => /^(prossima|precedente|successiva|avanti|indietro|prima|ultima|[0-9]{1,3}|>|>>|<|<<|«|»|‹|›)$/i.test(t));
  const rows = Array.from(document.querySelectorAll('tr')).filter(r => !r.querySelector('tr'));
  const aa = document.querySelector('select[name="aa"]');
  const course = document.querySelector('input[name="contesto"]');
  return JSON.stringify({
    totalText: around(/totale/i),
    pageText: around(/pag\.?\s*[0-9]+\s*(\/|di)\s*[0-9]+/i),
    emptyText: around(/nessun|non (sono|è) stat|non ci sono/i),
    pagerControls: pager.slice(0, 20),
    innermostRows: rows.length,
    rowsWithPreview: rows.filter(r => Array.from(r.querySelectorAll('a[href]')).some(a => a.href.includes('evn_preview_link'))).length,
    rowsWithDate: rows.filter(r => Array.from(r.cells).some(c => /\b\d{2}\/\d{2}\/\d{4}\b/.test(c.innerText))).length,
    cellsPerPreviewRow: Array.from(new Set(rows.filter(r => Array.from(r.querySelectorAll('a[href]')).some(a => a.href.includes('evn_preview_link'))).map(r => r.cells.length))),
    formHolds: { aa: aa ? aa.value : null, contesto: course ? course.value : null },
    yearsOffered: aa ? Array.from(aa.options).map(o => o.value) : null
  });
})()
"""#

@MainActor func describePage(_ session: RecmanWebSession, _ label: String) async {
    guard let webView = session.webView else { return say("  [\(label)] no page") }
    say("  [\(label)] at \(RecmanWebSession.redacted(webView.url))")
    say("  [\(label)] \(await RecmanWebSession.run(diagnostics, in: webView) ?? "(diagnostics failed)")")
}

@MainActor func describeCookies(_ cookies: [HTTPCookie]) {
    for cookie in cookies.sorted(by: { ($0.domain, $0.name) < ($1.domain, $1.name) }) {
        let lifetime = cookie.expiresDate.map { "expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "session"
        say("    \(cookie.name) @ \(cookie.domain)\(cookie.path) \(lifetime) secure:\(cookie.isSecure) httpOnly:\(cookie.isHTTPOnly)")
    }
}

/// The session file, written as BeepBar writes its own: 0600 in a 0700 folder, replaced whole.
/// `describe: false` prints only the counts (the `webeep` mode never lists cookie names).
@MainActor func save(_ session: RecmanWebSession, to file: URL, describe: Bool = true) async throws {
    let cookies = await session.cookies()
    let data = try RecmanSessionCodec.encode(cookies, ownerUserID: 0)
    let kept = try RecmanSessionCodec.decode(data).cookies
    let temporary = file.deletingLastPathComponent().appendingPathComponent(".session-\(UUID().uuidString).tmp")
    guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
    if rename(temporary.path, file.path) != 0 { throw CocoaError(.fileWriteUnknown) }
    say("saved \(kept.count) of \(cookies.count) cookies (Polimi only, unexpired)\(describe ? ":" : "")")
    if describe { describeCookies(kept) }
}

@MainActor func list(_ session: RecmanWebSession, code: String, year: Int) async {
    guard let key = RecmanCourseKey(courseCode: code, academicYear: year) else { return say("not a course code and year: \(code) \(year)") }
    say("listing \(code) \(key.academicYearLabel)…")
    let start = ContinuousClock.now
    do {
        let recordings = try await session.recordings(for: key)
        say("RESULT list OK \(recordings.count) recordings in \(elapsed(since: start))")
        await describePage(session, "last results page")
        if let newest = recordings.first {
            let playStart = ContinuousClock.now
            do {
                let player = try await session.playbackURL(for: newest)
                // The player's address carries the recording's id: only its shape is printed.
                let shape = player.path.contains("/recording/playback/") ? "recordingservice …/recording/playback/<id>" : "ldr.php?RCID=<id>"
                say("RESULT play OK newest recording's player is \(player.host ?? "?") \(shape) (\(elapsed(since: playStart)))")
            } catch {
                say("RESULT play FAILED \(error) (\(elapsed(since: playStart)))")
                await describePage(session, "preview")
            }
        }
    } catch {
        say("RESULT list FAILED \(error) after \(elapsed(since: start))")
        await describePage(session, "where it stopped")
    }
    // The empty state is the part of the layout BeepBar knows least: show what a search with no
    // results looks like.
    say("searching a course code with no recordings, to see the empty state…")
    do {
        let none = try await session.recordings(for: RecmanCourseKey(courseCode: "000000", academicYear: year)!)
        say("RESULT empty OK \(none.count) recordings")
    } catch {
        say("RESULT empty FAILED \(error)")
    }
    await describePage(session, "empty search")
}

@MainActor func run() async -> Int32 {
    let arguments = CommandLine.arguments
    if arguments.count >= 3, arguments[1] == "sync" {
        return await syncMode(state: URL(fileURLWithPath: arguments[2]), arguments: Array(arguments.dropFirst(3)))
    }
    if arguments.count >= 3, arguments[1] == "webeep" {
        let course = arguments.count >= 5 ? (code: arguments[3], year: Int(arguments[4]) ?? 0) : nil
        return await webeepMode(state: URL(fileURLWithPath: arguments[2]), course: course)
    }
    guard arguments.count >= 3, ["cold", "warm", "play", "lab"].contains(arguments[1]), !["play", "lab"].contains(arguments[1]) || arguments.count >= 5 else {
        say("usage: RecmanProbe cold|warm <state folder> [course code] [academic year] | play <state folder> <course code> <academic year> [n]")
        return 2
    }
    let mode = arguments[1]
    let file = URL(fileURLWithPath: arguments[2]).appendingPathComponent("session.plist")
    if mode == "lab" {
        if ProcessInfo.processInfo.environment["RECMAN_PROBE_LAB_PART"] == "3" {
            return await labThree(state: URL(fileURLWithPath: arguments[2]), code: arguments[3], year: Int(arguments[4]) ?? 0, index: arguments.count >= 6 ? Int(arguments[5]) ?? 1 : 1)
        }
        if ProcessInfo.processInfo.environment["RECMAN_PROBE_LAB_PART"] == "2" {
            return await labTwo(state: URL(fileURLWithPath: arguments[2]), code: arguments[3], year: Int(arguments[4]) ?? 0, index: arguments.count >= 6 ? Int(arguments[5]) ?? 1 : 1)
        }
        return await lab(state: URL(fileURLWithPath: arguments[2]), code: arguments[3], year: Int(arguments[4]) ?? 0, index: arguments.count >= 6 ? Int(arguments[5]) ?? 1 : 1)
    }
    if mode == "play" {
        return await play(state: URL(fileURLWithPath: arguments[2]), code: arguments[3], year: Int(arguments[4]) ?? 0, index: arguments.count >= 6 ? Int(arguments[5]) ?? 1 : 1)
    }
    let course = arguments.count >= 5 ? (arguments[3], Int(arguments[4]) ?? 0) : nil
    let session = RecmanWebSession()
    session.traceHandler = { say("  · \($0)") }
    defer { session.close() }

    if mode == "cold" {
        await session.open(cookies: [])
        say("Sign in to Polimi in the window that opens (it only opens if Polimi asks for you).")
        let start = ContinuousClock.now
        do {
            try await session.signIn()
        } catch {
            say("RESULT cold FAILED \(error) after \(elapsed(since: start))")
            await describePage(session, "where it stopped")
            return 1
        }
        say("RESULT cold OK reached the archive in \(elapsed(since: start))")
        await describePage(session, "archive")
        do { try await save(session, to: file) } catch { say("could not save the session: \(error)"); return 1 }
    } else {
        guard let data = FileManager.default.contents(atPath: file.path) else {
            say("no saved session: run cold first")
            return 1
        }
        let snapshot: RecmanSessionCodec.Snapshot
        do { snapshot = try RecmanSessionCodec.decode(data) } catch { say("RESULT warm FAILED unreadable session file: \(error)"); return 1 }
        say("restoring \(snapshot.cookies.count) cookies:")
        describeCookies(snapshot.cookies)
        await session.open(cookies: snapshot.cookies)
        let start = ContinuousClock.now
        do {
            try await session.reachArchive()
        } catch {
            say("RESULT warm FAILED \(error) after \(elapsed(since: start))")
            await describePage(session, "where it stopped")
            return 1
        }
        say("RESULT warm OK back in the archive without the user in \(elapsed(since: start))")
        do { try await save(session, to: file) } catch { say("could not save the session: \(error)") }
    }
    if let course { await list(session, code: course.0, year: course.1) }
    return 0
}

/// Gets back in from the saved session, finds a recording's player as BeepBar does, then hands it
/// to `WebexProbe` in a window sharing the same cookies.
@MainActor func play(state: URL, code: String, year: Int, index: Int) async -> Int32 {
    guard let key = RecmanCourseKey(courseCode: code, academicYear: year) else { say("not a course code and year: \(code) \(year)"); return 2 }
    let file = state.appendingPathComponent("session.plist")
    guard let data = FileManager.default.contents(atPath: file.path), let snapshot = try? RecmanSessionCodec.decode(data) else {
        say("no readable saved session: run cold first")
        return 1
    }
    let webexFile = state.appendingPathComponent("webex-cookies.plist")
    let webexCookies = loadWebexCookies(from: webexFile)
    say("restoring \(snapshot.cookies.count) Polimi cookies and \(webexCookies.count) Webex cookies from an earlier play run")
    let session = RecmanWebSession()
    session.traceHandler = { say("  · \($0)") }
    defer { session.close() }
    await session.open(cookies: snapshot.cookies + webexCookies)
    let start = ContinuousClock.now
    do {
        try await session.reachArchive()
        say("RESULT warm OK in \(elapsed(since: start))")
        let recordings = try await session.recordings(for: key)
        guard recordings.indices.contains(index - 1) else { say("RESULT list has only \(recordings.count) recordings"); return 1 }
        let player = try await session.playbackURL(for: recordings[index - 1])
        say("RESULT player found in \(elapsed(since: start))")
        try await save(session, to: file)
        guard let store = session.webView?.configuration.websiteDataStore else { say("no browser store"); return 1 }
        // First the way BeepBar would like to go: no player page at all.
        let directStart = ContinuousClock.now
        if let stream = await direct(player: player, store: store) {
            say("RESULT direct OK stream found in \(elapsed(since: directStart)) without opening Webex's page: \(streamShape(stream))")
        } else {
            let probe = WebexProbe(store: store)
            // RECMAN_PROBE_WINDOW_SECONDS shortens the wait for unattended runs.
            let seconds = Int(ProcessInfo.processInfo.environment["RECMAN_PROBE_WINDOW_SECONDS"] ?? "") ?? 300
            await probe.run(player: player, limit: .seconds(seconds))
            // Right after the sign-in: does the direct way work now?
            if let stream = await direct(player: player, store: store) {
                say("RESULT direct-after-login OK: \(streamShape(stream))")
            }
        }
        saveWebexCookies(await store.httpCookieStore.allCookies(), to: webexFile)
        return 0
    } catch {
        say("RESULT play FAILED \(error) after \(elapsed(since: start))")
        await describePage(session, "where it stopped")
        return 1
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
// No main menu on purpose (except in `webeep`, see webeep.swift): the sign-in window must take pasted passwords on its own
// (`RecmanSignInWebView`), so this checks the same path BeepBar relies on.
Task { @MainActor in
    let status = await run()
    exit(status)
}
application.run()
