import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// What the snapshot shows of the latest validation answer: only while that very account is
    /// connected, under the identity validated for the current token, site and epoch. Called by
    /// `publish`, so a sign-out, expiry, reset, account change or replaced token clears it there.
    func reconcileAccountInfo() {
        var info: WeBeepSiteInfo?
        if state.account.state == .connected, let accountInfo, validatedIdentity?.owner.userID == Int64(accountInfo.userID) {
            info = accountInfo
        }
        state.account.displayName = info?.displayName
        state.account.availableFunctions = info?.availableFunctions ?? []
    }
}
