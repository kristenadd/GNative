import AppKit
import Combine
import Sparkle

/// Checks for and installs updates with Sparkle. The feed URL, signing key and check interval are
/// in Info.plist; releases and their signed appcast.xml come from .github/workflows/release.yml.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    /// False while a check or install is already running.
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecks = false {
        didSet {
            if started, updater.automaticallyChecksForUpdates != automaticallyChecks {
                updater.automaticallyChecksForUpdates = automaticallyChecks
            }
        }
    }

    private let controller: SPUStandardUpdaterController
    private var updater: SPUUpdater { controller.updater }
    private var observers: Set<AnyCancellable> = []
    private var started = false

    private init() {
        // Debug builds and unit-test hosts don't check on their own: they'd always find the latest
        // release newer than themselves, and installing it would replace the development build.
        #if DEBUG
        let start = false
        #else
        let start = NSClassFromString("XCTestCase") == nil
        #endif
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil)
        started = start
        automaticallyChecks = updater.automaticallyChecksForUpdates
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canCheck in
                guard let self else { return }
                // An updater that hasn't started reports false, but checking starts it.
                self.canCheckForUpdates = canCheck || !self.started
            }
            .store(in: &observers)
    }

    func checkForUpdates() {
        if !started {
            controller.startUpdater()
            started = true
        }
        controller.checkForUpdates(nil)
    }
}
