import CryptoKit
import SwiftUI

/// Only the listener can confirm that the board made a sound. Persist that
/// decision on this Mac, never partial or failed Bluetooth writes.
struct ChessnutSound {
    enum State: String { case unavailable, untested, confirming, enabled, muted }
    private(set) var state: State
    private(set) var busy = false
    private(set) var keepMuted = false
    private let defaults: UserDefaults
    private let key: String?

    init(name: String? = nil, withoutResponse: Bool = false,
         boardID: UUID? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Two boards can advertise the same name. Keep raw Bluetooth IDs out of storage.
        key = boardID.map { id in
            let digest = SHA256.hash(data: Data(id.uuidString.utf8))
            return "chessnut.checkAlerts." + Data(digest).base64EncodedString()
        }
        let model = name?.lowercased().filter(\.isLetter) ?? ""
        // Some Pros identify as Air. Recheck the transport even for a known board.
        guard withoutResponse, model.hasPrefix("chessnutpro") || model.hasPrefix("chessnutair") else {
            state = .unavailable
            return
        }
        if let key, let saved = defaults.string(forKey: key),
           let choice = State(rawValue: saved), choice == .enabled || choice == .muted {
            state = choice
        } else {
            state = .untested
        }
    }

    mutating func test(write: () -> Bool) {
        guard state != .unavailable, state != .confirming else { return }
        busy = !write()
        guard !busy else { return }
        keepMuted = state == .muted
        state = .confirming
    }

    mutating func confirm(heard: Bool) {
        guard state == .confirming else { return }
        remember(heard ? (keepMuted ? .muted : .enabled) : .untested)
    }

    mutating func setEnabled(_ enabled: Bool) {
        guard state == .enabled || state == .muted else { return }
        remember(enabled ? .enabled : .muted)
    }

    private mutating func remember(_ choice: State) {
        state = choice
        if let key { defaults.set(choice == .untested ? nil : choice.rawValue, forKey: key) }
    }
}

struct ChessnutSoundControls: View {
    let board: ChessnutConnection

    var body: some View {
        switch board.sound.state {
        case .unavailable:
            Label("Board sound unavailable", systemImage: "speaker.slash")
                .font(.callout).foregroundStyle(Desk.muted)
        case .enabled, .muted:
            HStack {
                Toggle("Beep on check", isOn: Binding(get: { board.checkAlertsEnabled },
                                                     set: { board.sound.setEnabled($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .help("One beep on the Chessnut when either side gives check. Turn off for unaided play.")
                Spacer()
                Button("Test again", action: board.testBuzzer)
                    .buttonStyle(.plain).foregroundStyle(Desk.accent)
                    .accessibilityLabel("Test Chessnut buzzer again")
            }
        case .untested:
            DisclosureGroup("Board sound · Off") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Test this board’s buzzer once to enable check alerts on this Mac.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    Button("Test buzzer", systemImage: "speaker.wave.1", action: board.testBuzzer)
                        .buttonStyle(DeskButton())
                }
            }
        case .confirming:
            VStack(alignment: .leading, spacing: 6) {
                Text("Did the Chessnut itself beep?").font(.callout)
                HStack {
                    Button(board.sound.keepMuted ? "Yes, stay muted" : "Enable check alerts") {
                        board.sound.confirm(heard: true)
                    }
                    Button("No sound") { board.sound.confirm(heard: false) }
                }
                .buttonStyle(DeskButton())
            }
        }
        if board.sound.busy {
            Text("Board busy. Try again when the lights settle.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}
