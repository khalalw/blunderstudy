extension AppUpdates {
    // Manual installation stays available when the player declines daily checks.
    var showUpdate: (@MainActor () -> Void)? {
        guard isPublic, choice != nil, current != nil else { return nil }
        return installer
    }
}

#if canImport(Sparkle)
import Foundation
import Sparkle
import TrainerCore

/// Only distribution builds link Sparkle. The existing opt-in check owns the daily
/// schedule. Start the interactive updater only when the player requests it.
@MainActor
final class UpdateInstaller: NSObject, SPUUpdaterDelegate {
    private let online: OnlinePlay
    private let library: Library
    private weak var updates: AppUpdates?
    private lazy var controller: SPUStandardUpdaterController = {
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
        )
        controller.updater.userAgentString = blunderstudyUserAgent
        controller.startUpdater()
        return controller
    }()

    init(online: OnlinePlay, library: Library, updates: AppUpdates) {
        self.online = online
        self.library = library
        self.updates = updates
        super.init()
    }

    func show() {
        guard !online.locked else { return }
        controller.checkForUpdates(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updates, !online.locked else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        // The provider may have taken over while the feed was in flight.
        guard !online.locked else { throw CocoaError(.userCancelled) }
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip, let version = AppVersion(item.displayVersionString) {
            updates?.skip(version)
        }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        // A game or a library operation may have started during the download.
        updates?.shouldRelaunch(online: online, library: library) ?? false
    }
}
#endif
