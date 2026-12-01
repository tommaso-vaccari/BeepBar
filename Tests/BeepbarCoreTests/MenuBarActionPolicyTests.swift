import Testing
@testable import BeepbarCore

struct MenuBarActionPolicyTests {
    @Test(arguments: [
        (true, false, MenuBarAccountCondition.connected, true, MenuBarAction.cancelSync),
        (true, true, .connected, true, .cancelSync),
        (false, true, .connected, true, .retryRecovery),
        (false, true, .loginRequired, true, .retryRecovery),
        (false, false, .loginRequired, true, .signIn),
        (false, false, .credentialUnavailable, true, .retryCredentialStorage),
        (false, false, .connected, false, .openSettings),
        (false, false, .connected, true, .synchronize)
    ])
    func resolvesAction(_ active: Bool, _ recoveryBlocked: Bool, _ account: MenuBarAccountCondition, _ root: Bool, _ expected: MenuBarAction) {
        #expect(MenuBarActionPolicy.action(syncActive: active, recoveryBlocked: recoveryBlocked, account: account, hasRoot: root) == expected)
    }
}
