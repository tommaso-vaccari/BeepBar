// The host's browser for the recordings (#489): commands go out through one callback, events, answers
// and questions come back. Contract: docs/windows-c-api.md, "Recordings page".

import BeepbarCore
import BeepbarEngine
import Foundation

/// C signature of `beepbar_page_callback_t`: (context, command, number, text).
public typealias PageCommandCallback = @convention(c) (UnsafeMutableRawPointer?, Int32, UInt64, UnsafePointer<CChar>?) -> Void

/// The host's callback and context, only handed back to the host.
private struct PageTarget: @unchecked Sendable {
    let callback: PageCommandCallback
    let context: UnsafeMutableRawPointer?
}

@_cdecl("beepbar_host_set_page")
public func beepbarHostSetPage(_ engine: UnsafeMutableRawPointer?, _ callback: PageCommandCallback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    onPages(of: engine) { handle in
        guard let callback else {
            handle.pages.detach()
            return .ok
        }
        let (target, gate) = (PageTarget(callback: callback, context: context), handle.gate)
        handle.pages.attach { command, number, text in
            gate.runCallback {
                guard let text else { return target.callback(target.context, command.rawValue, number, nil) }
                text.withCString { target.callback(target.context, command.rawValue, number, $0) }
            }
        }
        return .ok
    }
}

@_cdecl("beepbar_host_page_event")
public func beepbarHostPageEvent(
    _ engine: UnsafeMutableRawPointer?, _ event: Int32, _ command: UInt64, _ navigation: UInt64, _ url: UnsafePointer<CChar>?, _ isLoading: Int32
) -> Int32 {
    onPages(of: engine) { handle in
        guard let isLoading = boolean(isLoading), let url = optionalText(url) else { return .invalidArgument }
        let reported: PageEvent
        switch event {
        case 1: reported = .loadStarted(navigation: navigation)
        case 2: reported = .loadRedirected(navigation: navigation)
        case 3: reported = .loadFinished(navigation: navigation)
        case 4: reported = .loadFailed(navigation: navigation)
        case 5: reported = .processEnded
        case 6: reported = .cookiesChanged
        case 7: reported = .windowClosed
        default: return .invalidArgument
        }
        handle.pages.received(reported, command: command, url: url.value, isLoading: isLoading)
        return .ok
    }
}

@_cdecl("beepbar_host_page_answer")
public func beepbarHostPageAnswer(
    _ engine: UnsafeMutableRawPointer?, _ request: UInt64, _ text: UnsafePointer<CChar>?, _ url: UnsafePointer<CChar>?, _ isLoading: Int32
) -> Int32 {
    onPages(of: engine) { handle in
        guard let isLoading = boolean(isLoading), let text = optionalText(text), let url = optionalText(url) else { return .invalidArgument }
        handle.pages.answered(request, text.value, url: url.value, isLoading: isLoading)
        return .ok
    }
}

/// 1 when the browser goes on, 0 when it does not, a negative status when nothing was asked.
@_cdecl("beepbar_host_page_decide")
public func beepbarHostPageDecide(
    _ engine: UnsafeMutableRawPointer?, _ question: Int32, _ command: UInt64, _ url: UnsafePointer<CChar>?, _ value: Int32
) -> Int32 {
    var goesOn = false
    let status = onPages(of: engine) { handle in
        guard let url = optionalText(url) else { return .invalidArgument }
        switch question {
        case 1:
            guard let url = url.value, let isMainFrame = boolean(value) else { return .invalidArgument }
            goesOn = handle.pages.decide(.navigation(url: url, isMainFrame: isMainFrame), command: command)
        case 2:
            goesOn = handle.pages.decide(.serverError(status: Int(value)), command: command)
        case 3:
            guard let url = url.value, let hasTargetFrame = boolean(value) else { return .invalidArgument }
            goesOn = handle.pages.decide(.newWindow(url: url, hasTargetFrame: hasTargetFrame), command: command)
        default: return .invalidArgument
        }
        return .ok
    }
    return status == EngineStatus.ok.rawValue ? (goesOn ? 1 : 0) : status
}

private func onPages(of engine: UnsafeMutableRawPointer?, _ apply: (EngineHandle) -> EngineStatus) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() || handle.isShuttingDown { return EngineStatus.state.rawValue }
    return apply(handle).rawValue
}

/// NULL is no text. nil only for malformed UTF-8.
private func optionalText(_ pointer: UnsafePointer<CChar>?) -> (value: String?, Void)? {
    guard pointer != nil else { return (nil, ()) }
    return EngineFactory.string(fromC: pointer).map { ($0, ()) }
}
