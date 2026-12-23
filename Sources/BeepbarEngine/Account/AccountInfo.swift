import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// What the snapshot shows of the latest validation answer: only under the identity validated for
    /// the current token, site and epoch. An expired credential keeps it, as 4.0.x keeps `siteInfo`.
    /// Called by `publish`, so a sign-out, reset, account change or replaced token clears it there.
    func reconcileAccountInfo() {
        var info: WeBeepSiteInfo?
        if let accountInfo, validatedIdentity?.owner.userID == Int64(accountInfo.userID) {
            info = accountInfo
        }
        state.account.displayName = info?.displayName
        state.account.availableFunctions = info?.availableFunctions ?? []
    }
}
