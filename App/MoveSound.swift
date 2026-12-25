import AppKit
import SwiftUI
import TrainerCore

enum MoveSound: String, CaseIterable {
    case move = "move-self", capture, castle

    // No context is the default for every other board, including training and capture.
    enum Context { case replay, analysis, sparring }

    static func effect(from old: ReplayFrame, to new: ReplayFrame, in context: Context) -> Self? {
        guard let transition = old.transition(to: new),
              !transition.backwards || context != .sparring else { return nil }
        if transition.slides.count == 2 { return .castle }
        return transition.captured == nil ? .move : .capture
    }

    var resource: URL? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.url(forResource: rawValue, withExtension: "wav", subdirectory: "MoveSounds")
    }
}

@MainActor final class MoveSoundPlayer {
    static let shared = MoveSoundPlayer()
    private var sounds: [MoveSound: NSSound] = [:]
    private var playing: NSSound?

    func play(_ effect: MoveSound) {
        if sounds[effect] == nil, let file = effect.resource {
            sounds[effect] = NSSound(contentsOf: file, byReference: false)
        }
        stop()
        guard let sound = sounds[effect] else { return }
        sound.volume = 0.35
        sound.currentTime = 0
        if sound.play() { playing = sound }
    }

    func stop() {
        playing?.stop()
        playing = nil
    }
}

extension EnvironmentValues {
    @Entry var playMoveSound: @MainActor (MoveSound) -> Void = { MoveSoundPlayer.shared.play($0) }
}
