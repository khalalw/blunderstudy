import SwiftUI
import TrainerCore

/// Keep clock selection local to this setup. Never start a later session timed by surprise.
struct SparringTimeChoice {
    enum Preset: String, CaseIterable {
        case off = "Off", ten = "10+0", fifteen = "15+10", custom = "Custom"
    }

    var preset = Preset.off
    var instant = false
    var minutes = "5"
    var seconds = "0"
    var increment = "3"

    var timed: Bool { preset != .off }
    var valid: Bool { !timed || control != nil }

    var control: SparringTimeControl? {
        switch preset {
        case .off: return nil
        case .ten: return SparringTimeControl(base: 600, increment: 0)
        case .fifteen: return SparringTimeControl(base: 900, increment: 10)
        case .custom:
            // Validate the current text, including an unfinished edit, before starting.
            guard let m = Int(minutes), (0...180).contains(m),
                  let s = Int(seconds), (0...59).contains(s),
                  let added = Int(increment), (0...60).contains(added) else { return nil }
            return SparringTimeControl(base: m * 60 + s, increment: added)
        }
    }
}

struct SparringTimeFields: View {
    @Binding var timing: SparringTimeChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                field("Minutes", "Starting minutes", $timing.minutes)
                field("Seconds", "Starting seconds", $timing.seconds)
                field("Increment (s)", "Seconds added per move", $timing.increment)
            }
            if !timing.valid {
                Text("Use 1 second to 180 minutes per side. Seconds run from 0 to 59 and increment from 0 to 60.")
                    .font(.callout).foregroundStyle(Desk.warning)
            }
        }
    }

    private func field(_ label: String, _ name: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(Desk.muted).accessibilityHidden(true)
            TextField(name, text: value, prompt: Text("0"))
                .textFieldStyle(.roundedBorder).monospacedDigit().accessibilityLabel(name)
        }
    }
}
