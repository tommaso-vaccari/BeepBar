import BeepbarCore
import BeepbarEngine
import Foundation

/// What an engine snapshot means for the settings, account, course list and folder that
/// `WeBeepAuthenticationController` publishes today (#464). Pure: nothing is read from disk, so a
/// value is only as new as its snapshot.
struct EngineViewState: Equatable {
    // MARK: Settings

    var language: AppLanguage
    var needsOnboarding: Bool
    var selectedSite: MoodleSite
    var automaticSyncEnabled: Bool
    var automaticSyncInterval: Int
    var dataSaverEnabled: Bool
    var notificationsEnabled: Bool
    var enabledCourseIDs: Set<Int64>

    // MARK: Account

    var hasStoredCredential: Bool
    var accountState: AccountState
    /// The stored token could not be read or saved: 4.0.x shows that as the sync failure it sets, not
    /// as a signed-out account.
    var credentialUnavailable: Bool
    /// The launch found a stored token it could not read. Unlike `credentialUnavailable` it says that a
    /// token is there, and a blocked recovery does not hide it.
    var credentialUnreadable: Bool
    /// A token is being validated. The controller's `isAuthenticating` is also true while the sign-in
    /// window is open, which only the host knows.
    var isAuthenticating: Bool
    var authenticationFeedback: BilingualText?
    var accountFullName: String?
    var userID: Int?
    var availableFunctions: Set<String>
    var signIn: SignInSnapshot

    // MARK: Folder

    var rootID: UUID?
    /// `nil` also for a folder found not to be reachable, which 4.0.x shows as no folder. That is
    /// only known once the engine has tried to open it.
    var rootURL: URL?
    /// Only `.authorized` lets a run or a file action use the folder (#581).
    var rootAuthorization: RootAuthorization
    var readOnlyFolderUserID: Int64?
    /// Why the folder in use is not usable; `nil` when it is, or none is configured.
    var rootMessage: BilingualText?
    /// The folder's question or notice (#621); `nil` when there is nothing to answer.
    var rootPrompt: RootPrompt?
    /// A folder just picked that could not be used, or why the folder in use cannot be opened.
    var rootError: BilingualText?
    var recoveryBlocked: Bool

    // MARK: Course list

    /// The folder of each listed course.
    var courseFolders: [Int64: String]
    var courses: [RemoteCourseSummary]
    var courseListFreshness: CourseListFreshness
    var isLoadingCourses: Bool
    var courseLoadError: BilingualText?
    var courseRenameErrors: [Int64: BilingualText]
    var renamingCourseID: Int64?
    /// The palette index of each listed course: the student's choice, else the automatic one.
    var courseHues: [Int64: Int]

    // MARK: Files of a course

    var materials: MaterialsSnapshot
    var organize: OrganizeSnapshot?
    var moduleFolders: ModuleFoldersSnapshot?
    var isMovingFolders: Bool

    /// `needsOnboardingAtLaunch` is decided once per launch (`resolveNeedsOnboarding`): choosing a
    /// folder during onboarding does not end it, completing it does.
    init(_ snapshot: EngineSnapshot, needsOnboardingAtLaunch: Bool) {
        let settings = snapshot.settings
        language = snapshot.language
        needsOnboarding = needsOnboardingAtLaunch && !settings.onboardingCompleted
        selectedSite = MoodleSite.site(id: settings.moodleSite)
        automaticSyncEnabled = settings.autoSync
        automaticSyncInterval = settings.autoSyncInterval
        dataSaverEnabled = settings.dataSaver
        notificationsEnabled = settings.notificationsEnabled
        enabledCourseIDs = settings.enabledCourses

        let account = snapshot.account
        hasStoredCredential = account.state != .notConnected
        accountState = switch account.state {
        case .notConnected: .notConnected
        case .connected: .connected
        case .expired: .expired
        }
        credentialUnavailable = snapshot.sync.phase == .failed(.credentialUnavailable)
        credentialUnreadable = account.credentialUnreadable
        isAuthenticating = account.isAuthenticating
        authenticationFeedback = account.feedback
        accountFullName = account.displayName
        userID = account.userID ?? account.validatedUserID
        availableFunctions = account.availableFunctions
        signIn = snapshot.signIn

        rootID = settings.rootID
        rootURL = snapshot.root.state == .unavailable(.folderNotReachable)
            ? nil : settings.rootPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        rootAuthorization = snapshot.root.state
        readOnlyFolderUserID = snapshot.root.readOnlyUserID
        rootMessage = snapshot.root.message
        rootPrompt = RootPrompt(snapshot)
        let list = snapshot.courses
        rootError = list.rootError
        recoveryBlocked = list.recoveryBlocked

        courseFolders = Dictionary(list.courses.map { ($0.id, $0.folder) }, uniquingKeysWith: { first, _ in first })
        courses = list.courses.map {
            RemoteCourseSummary(
                id: $0.id, shortName: $0.shortName, displayName: $0.displayName, isVisible: $0.isVisible,
                startDate: $0.startDate, endDate: $0.endDate, imageURL: $0.imageURL)
        }
        courseListFreshness = list.freshness
        isLoadingCourses = list.isLoading
        courseLoadError = list.loadError
        courseRenameErrors = list.renameErrors
        renamingCourseID = list.renamingCourseID
        courseHues = Dictionary(list.courses.map { ($0.id, $0.hueIndex) }, uniquingKeysWith: { first, _ in first })

        materials = snapshot.materials
        organize = snapshot.organize
        moduleFolders = snapshot.moduleFolders
        isMovingFolders = snapshot.isMovingFolders
    }

    /// One change for each field that differs from `old`, so assigning them publishes nothing that
    /// did not change (#94). In the order to assign them: a later property's observer may read an
    /// earlier one (`hasStoredCredential` clears the feedback, `courses` reads the folders).
    func changes(from old: EngineViewState) -> [EngineViewChange] {
        var changes: [EngineViewChange] = []
        func add<Value: Equatable>(_ field: KeyPath<EngineViewState, Value>, _ change: (Value) -> EngineViewChange) {
            if self[keyPath: field] != old[keyPath: field] { changes.append(change(self[keyPath: field])) }
        }
        add(\.language, EngineViewChange.language)
        add(\.selectedSite, EngineViewChange.selectedSite)
        add(\.needsOnboarding, EngineViewChange.needsOnboarding)
        add(\.automaticSyncEnabled, EngineViewChange.automaticSyncEnabled)
        add(\.automaticSyncInterval, EngineViewChange.automaticSyncInterval)
        add(\.dataSaverEnabled, EngineViewChange.dataSaverEnabled)
        add(\.notificationsEnabled, EngineViewChange.notificationsEnabled)
        add(\.hasStoredCredential, EngineViewChange.hasStoredCredential)
        add(\.accountState, EngineViewChange.accountState)
        add(\.credentialUnavailable, EngineViewChange.credentialUnavailable)
        add(\.credentialUnreadable, EngineViewChange.credentialUnreadable)
        add(\.isAuthenticating, EngineViewChange.isAuthenticating)
        add(\.authenticationFeedback, EngineViewChange.authenticationFeedback)
        add(\.accountFullName, EngineViewChange.accountFullName)
        add(\.userID, EngineViewChange.userID)
        add(\.availableFunctions, EngineViewChange.availableFunctions)
        add(\.signIn, EngineViewChange.signIn)
        // One change, so a host never holds the new folder's id with the old folder's path.
        if rootID != old.rootID || rootURL != old.rootURL || rootAuthorization != old.rootAuthorization {
            changes.append(.root(id: rootID, url: rootURL, authorization: rootAuthorization))
        }
        add(\.readOnlyFolderUserID, EngineViewChange.readOnlyFolderUserID)
        add(\.rootMessage, EngineViewChange.rootMessage)
        add(\.rootPrompt, EngineViewChange.rootPrompt)
        add(\.rootError, EngineViewChange.rootError)
        add(\.recoveryBlocked, EngineViewChange.recoveryBlocked)
        add(\.enabledCourseIDs, EngineViewChange.enabledCourseIDs)
        add(\.courseFolders, EngineViewChange.courseFolders)
        add(\.courses, EngineViewChange.courses)
        add(\.courseListFreshness, EngineViewChange.courseListFreshness)
        add(\.isLoadingCourses, EngineViewChange.isLoadingCourses)
        add(\.courseLoadError, EngineViewChange.courseLoadError)
        add(\.courseRenameErrors, EngineViewChange.courseRenameErrors)
        add(\.renamingCourseID, EngineViewChange.renamingCourseID)
        add(\.courseHues, EngineViewChange.courseHues)
        add(\.isMovingFolders, EngineViewChange.isMovingFolders)
        // Last: what they read (the folder, the account) is assigned by then.
        add(\.materials, EngineViewChange.materials)
        add(\.organize, EngineViewChange.organize)
        add(\.moduleFolders, EngineViewChange.moduleFolders)
        return changes
    }
}

/// One field of `EngineViewState` that changed. The controller's setters are private, so it assigns
/// them itself, one case per property.
enum EngineViewChange: Equatable {
    case language(AppLanguage)
    case selectedSite(MoodleSite)
    case needsOnboarding(Bool)
    case automaticSyncEnabled(Bool)
    case automaticSyncInterval(Int)
    case dataSaverEnabled(Bool)
    case notificationsEnabled(Bool)
    case hasStoredCredential(Bool)
    case accountState(AccountState)
    case credentialUnavailable(Bool)
    case credentialUnreadable(Bool)
    case isAuthenticating(Bool)
    case authenticationFeedback(BilingualText?)
    case accountFullName(String?)
    case userID(Int?)
    case availableFunctions(Set<String>)
    case signIn(SignInSnapshot)
    case root(id: UUID?, url: URL?, authorization: RootAuthorization)
    case readOnlyFolderUserID(Int64?)
    case rootMessage(BilingualText?)
    case rootPrompt(RootPrompt?)
    case rootError(BilingualText?)
    case recoveryBlocked(Bool)
    case enabledCourseIDs(Set<Int64>)
    case courseFolders([Int64: String])
    case courses([RemoteCourseSummary])
    case courseListFreshness(CourseListFreshness)
    case isLoadingCourses(Bool)
    case courseLoadError(BilingualText?)
    case courseRenameErrors([Int64: BilingualText])
    case renamingCourseID(Int64?)
    case courseHues([Int64: Int])
    // Not part of `EngineViewState`: the host compares and delivers these whole models itself.
    case sync(SyncStatusSnapshot)
    case choices(ChoicesSnapshot)
    case fileNewsSeen(FileNewsSeen)
    case notifications(NotificationsSnapshot)
    case isMovingFolders(Bool)
    case materials(MaterialsSnapshot)
    case organize(OrganizeSnapshot?)
    case moduleFolders(ModuleFoldersSnapshot?)
}
