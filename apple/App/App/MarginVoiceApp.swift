import SwiftData
import SwiftUI

@main
struct MarginVoiceApp: App {
  @State private var store: BookStore
  @State private var settings: AppSettings
  @State private var session: SessionHost
  @State private var conversions: ConversionCenter
  @State private var sync: SyncCenter
  @Environment(\.scenePhase) private var scenePhase
  private let container: ModelContainer
  /// The library store could not be opened.
  private let openError: String?

  init() {
    let store = BookStore()
    let settings = AppSettings()
    _store = State(initialValue: store)
    _settings = State(initialValue: settings)
    ThemeStore.shared.apply(settings)
    let session = SessionHost(store: store, settings: settings)
    _session = State(initialValue: session)
    let conversions = ConversionCenter(store: store, settings: settings)
    _conversions = State(initialValue: conversions)
    do {
      container = try ModelContainer(
        for: Schema(versionedSchema: DraftTalkCurrentSchema.self), migrationPlan: DraftTalkMigrationPlan.self,
        // the app has an iCloud container (for sync through iCloud Drive), which would otherwise
        // switch SwiftData to CloudKit: the library stays a local store
        configurations: ModelConfiguration(cloudKitDatabase: .none))
      openError = nil
    } catch {
      // Never an empty store in its place: that would hide every comment, and tidying up against it would
      // remove the books' folders. The app says what happened instead of ending at every launch.
      openError = error.localizedDescription
      // swiftlint:disable:next force_try
      container = try! ModelContainer(
        for: Schema(versionedSchema: DraftTalkCurrentSchema.self),
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    }
    let sync = SyncCenter()
    if openError == nil {
      store.removeLeftovers(context: container.mainContext)
      store.recoverRecordings(context: container.mainContext)
      BookStore.removeTemporaryFiles()
      sync.attach(context: container.mainContext, store: store, session: session)
    }
    _sync = State(initialValue: sync)
  }

  var body: some Scene {
    WindowGroup {
      if let openError {
        LibraryUnavailableView(message: openError)
      } else {
        root
      }
    }
    .modelContainer(container)
  }

  private var root: some View {
    RootView()
      .environment(store)
      .environment(settings)
      .environment(session)
      .environment(conversions)
      .environment(sync)
      // leaving the app hands this device's comments over; coming back fetches the others'
      .onChange(of: scenePhase) { _, phase in
        switch phase {
        case .background: sync.syncLeavingApp()
        case .active: sync.syncSoon()
        default: break
        }
      }
      .preferredColorScheme(settings.colorTheme.colorScheme)
      .foregroundStyle(Theme.textPrimary)
      .tint(Theme.accent)
      .onChange(of: settings.colorTheme) { ThemeStore.shared.apply(settings) }
      .followsSystemContrast()
      // the home screen icon follows the settings (alternate app icons)
      .task(id: settings.appIconName) { await AppIconSwitcher.apply(settings.appIconName) }
      .onChange(of: settings.bookFont) { ThemeStore.shared.apply(settings) }
  }
}
