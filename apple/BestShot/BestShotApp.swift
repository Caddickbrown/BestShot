import SwiftUI
import SwiftData

@main
struct BestShotApp: App {
    /// Shared SwiftData container holding projects + media metadata.
    /// Media bytes and thumbnails live on disk (see `MediaStore`); the store
    /// only holds lightweight metadata + relative file paths.
    let container: ModelContainer
    @AppStorage(Appearance.key) private var appearance = Appearance.fallback

    /// The tests run inside this app, and must never open a real library.
    private static var underTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        BrandFonts.register()
        #if os(iOS)
        BrandBars.apply()
        #endif
        do {
            if Self.underTest {
                container = try ModelContainer(for: Project.self, MediaItem.self, AssetReview.self, RankedOrder.self,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            } else {
                container = try ModelContainer(for: Project.self, MediaItem.self, AssetReview.self, RankedOrder.self)
            }
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
        // The working copies: opened now so copies untouched for 7 days are cleared at launch.
        _ = WorkingCopies.shared
        #if os(iOS)
        MonitorDisplay.shared.start(container: container)
        BestShotCommandMenu.install()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // The table follows this; judging screens are always the viewfinder.
                .preferredColorScheme(appearance.scheme)
                .tint(Theme.accent)
                #if os(iOS)
                .monitorFolderPicker()
                #endif
        }
        .modelContainer(container)
        #if os(macOS)
        .commands {
            CommandGroup(replacing: .help) {
                // Placeholder; the in-app "?" shortcut opens the shortcut sheet.
            }
        }
        #endif
    }
}
