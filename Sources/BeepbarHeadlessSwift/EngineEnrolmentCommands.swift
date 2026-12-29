// The host's confirmation of an enrolment an agent asked for (#602). `beepbar_cli_execute` reaches none
// of this. Contract: docs/windows-c-api.md, "Confirming an enrolment".

import BeepbarEngine
import Foundation

/// C signature of `beepbar_enrolment_callback_t`: (context, JSON of the request or NULL).
public typealias EnrolmentCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
/// C signature of `beepbar_open_page_callback_t`: (context, address), nonzero when opened.
public typealias OpenPageCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Int32

/// The host's callbacks and context, only handed back to the host.
private struct EnrolmentTarget: @unchecked Sendable {
    let changed: EnrolmentCallback
    let openPage: OpenPageCallback
    let context: UnsafeMutableRawPointer?
}

private let maximumKeyBytes = 1_024

@_cdecl("beepbar_host_set_enrolment")
public func beepbarHostSetEnrolment(
    _ engine: UnsafeMutableRawPointer?, _ changed: EnrolmentCallback?, _ openPage: OpenPageCallback?, _ context: UnsafeMutableRawPointer?
) -> Int32 {
    report(to: engine) { handle in
        guard let changed, let openPage else {
            handle.enrolment.detach()
            return .ok
        }
        let (target, gate) = (EnrolmentTarget(changed: changed, openPage: openPage, context: context), handle.gate)
        handle.enrolment.attach(changed: { json in
            gate.runCallback {
                guard let json else { return target.changed(target.context, nil) }
                json.withCString { target.changed(target.context, $0) }
            }
        }, openPage: { url in
            var opened = false
            gate.runCallback { opened = url.withCString { target.openPage(target.context, $0) } != 0 }
            return opened
        })
        return .ok
    }
}

/// Only for a press of the user on the host's own dialog.
@_cdecl("beepbar_enrolment_answer")
public func beepbarEnrolmentAnswer(
    _ engine: UnsafeMutableRawPointer?, _ id: UnsafePointer<CChar>?, _ confirmed: Int32, _ key: UnsafePointer<CChar>?
) -> Int32 {
    report(to: engine) { handle in
        guard let id = EngineFactory.string(fromC: id).flatMap(UUID.init(uuidString:)) else { return .invalidArgument }
        let text = EngineFactory.string(fromC: key)
        guard key == nil || text.map({ $0.utf8.count <= maximumKeyBytes }) == true else { return .invalidArgument }
        handle.enrolment.answer(id, confirmed: confirmed != 0, key: text)
        return .ok
    }
}
