import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// `.verifyCredential`: reads the stored token and asks about it off the actor.
    func beginVerification() -> CourseOutcome {
        guard let factory = platform.accountValidator else { return .rejected(.unsupported) }
        guard state.account.state != .notConnected else { return .rejected(.notSignedIn) }
        guard !state.account.isAuthenticating, state.account.credentialCheck != .running, !state.isMovingFolders else {
            return .rejected(.busy)
        }
        // Asked before the token is read: one replaced behind the engine drops the identity.
        let known = knownUserIDs()
        let token: String
        do {
            token = try loadRunToken()
        } catch {
            // As `.credentialStorageFailed`: anything but a failed write forgets the account.
            if (error as? CredentialStoreError) != .write { loseAccount() }
            return CourseOutcome()
        }
        state.account.credentialCheck = .running
        verifySerial += 1
        let serial = verifySerial
        let stamp = courseStamp
        let validator = factory(courseSite)
        intake.beginWork()
        Task { [weak self, intake] in
            defer { intake.endWork() }
            let result: Result<WeBeepSiteInfo, any Error>
            do { result = .success(try await validator.validateToken(token)) } catch { result = .failure(error) }
            await self?.finishVerification(serial: serial, stamp: stamp, known: known, token: token, result: result)
        }
        return CourseOutcome()
    }

    /// Every user id held for this account on this site, in memory or recorded at the last validation.
    private func knownUserIDs() -> Set<Int64> {
        var known: Set<Int64> = []
        if let userID = state.account.userID { known.insert(Int64(userID)) }
        if let userID = accountInfo?.userID { known.insert(Int64(userID)) }
        if let owner = ownership.identity?.owner, owner.siteID == courseSite.id { known.insert(owner.userID) }
        if let record = storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity),
           record.siteID == courseSite.id {
            known.insert(record.userID)
        }
        return known
    }

    private func finishVerification(
        serial: UInt64, stamp: CourseStamp, known: Set<Int64>, token: String, result: Result<WeBeepSiteInfo, any Error>
    ) async {
        guard serial == verifySerial, !state.isShutDown else {
            platform.log.log(.info, "stale credential check discarded")
            return
        }
        // The answer is about one token: if another is stored by now, it says nothing about it, not even
        // that it expired. The next check or refresh asks about the stored one.
        guard state.account.accountEpoch == stamp.account, courseSite.id == stamp.site, state.account.state != .notConnected,
              (try? platform.credentials.load()) == token else {
            state.account.credentialCheck = nil
            publish([.account], rejection: nil)
            platform.log.log(.info, "stale credential check discarded")
            return
        }
        switch result {
        case .failure(let error):
            var events: [EngineEvent] = [.account]
            let failure = error as? WeBeepAPIError
            state.account.credentialCheck = .failed(failure)
            if failure == .invalidToken, state.account.state == .connected {
                if updateSettings([.credentialExpired(true)]) { events.append(.settings) }
                state.account.state = .expired
            }
            publish(events, rejection: nil)
        case .success(let info):
            // Asked again: another token may have been stored, validated and replaced during the check.
            let anotherUser = known.union(knownUserIDs()).contains { $0 != Int64(info.userID) }
            if anotherUser {
                // A move in flight holds the old account's files; the next check takes the token over.
                guard !state.isMovingFolders else {
                    state.account.credentialCheck = nil
                    publish([.account], rejection: nil)
                    return
                }
                // What a sign-out followed by a sign-in forgets, without touching the stored token.
                resetAccount()
            } else {
                clearFailureRecords()
            }
            // A visible list the expiry kept from loading loads now; one still current is not asked again.
            listVisibility.wantsRefresh = listVisibility.visible
            state.account.state = .connected
            state.account.feedback = nil
            state.account.userID = info.userID
            state.account.credentialCheck = .verified
            recordIdentity(userID: info.userID, token: token)
            accountInfo = info
            var events: [EngineEvent] = []
            if updateSettings([.credentialExpired(false)]) { events.append(.settings) }
            publish(events + [.account] + (anotherUser ? [.courses] : []), rejection: nil)
            if await resolveOwnership() {
                publish([.courses], rejection: nil)
                if anotherUser { refreshOpenMaterials() } else { await rootWasAuthorized() }
            }
            if anotherUser { await restoreChoicesAfterLogin() }
        }
    }
}
