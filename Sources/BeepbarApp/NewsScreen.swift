import SwiftUI
import BeepbarCore

/// Slice 3f (issue #337 skeleton): Novità. Until 3f lands it is today's Activity page: the last
/// sync's changes and «Da risolvere», scrolled there when a route asks (`ShellRouter.goToResolve`).
struct NewsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter

    var body: some View {
        ActivityPage(authentication: authentication, scrollRequest: router.activityScrollRequest,
                     openedToResolve: router.openedToResolve, consumeRequest: router.consumeActivityRequest,
                     selectionChanged: { [router] in router.selectedActivityFile = $0 })
    }
}
