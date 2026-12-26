import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// What the snapshot shows of the latest validation answer: only under the identity validated for
    /// the current token, site and epoch. An expired credential keeps it, as 4.0.x keeps `siteInfo`.
    /// Called by `publish`, so a sign-out, reset, account change or replaced token clears it there.
    func reconcileAccountInfo() {
        var info: WeBeepSiteInfo?
        // The shown id must be the answer's too: a token replaced behind the engine revalidates the
        // identity but leaves `account.userID` naming the previous person.
        if let accountInfo, validatedIdentity?.owner.userID == Int64(accountInfo.userID),
           state.account.userID == nil || state.account.userID == accountInfo.userID {
            info = accountInfo
        }
        state.account.validatedUserID = validatedIdentity.map { Int($0.owner.userID) }
        state.account.displayName = info == nil ? nil : accountDisplayName
        state.account.availableFunctions = info?.availableFunctions ?? []
    }
}
