import SwiftUI
import BeepbarCore

/// Slice 3a (issue #337 skeleton): Home. Until 3a lands it is today's course table (`HomePage`):
/// every course, the switch that syncs it, its folder and the «Da risolvere» banner, so nothing
/// that page offers today goes missing behind the new sidebar.
struct HomeScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let open: (ShellRoute) -> Void

    var body: some View {
        HomePage(authentication: authentication, open: open)
    }
}
