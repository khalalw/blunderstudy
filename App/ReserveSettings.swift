import SwiftUI
import TrainerCore

struct ReserveSettings: View {
    @AppStorage("examples.reserves") private var data = Data()
    @State private var customize = false

    private var reserves: PuzzleReserves {
        get { PuzzleReserves(data: data) }
        nonmutating set { data = newValue.data }
    }

    private var preset: Binding<Int> {
        Binding(get: {
            if customize { return 0 }
            let current = reserves
            return [5, 10, 20].first { count in
                ExampleSkill.allCases.allSatisfy { current.target(for: $0) == count }
            } ?? 0
        }, set: { count in
            customize = count == 0
            guard count > 0 else { return }
            var updated = reserves
            for skill in ExampleSkill.allCases { updated.setTarget(count, for: skill) }
            reserves = updated
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Automatic puzzle preparation").font(.title3.bold()).accessibilityHidden(true)
                Spacer()
                Toggle("Automatic puzzle preparation", isOn: Binding(
                    get: { reserves.enabled }, set: { reserves.enabled = $0 }
                )).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityLabel("Automatic puzzle preparation")
            }
            Text("Stockfish prioritizes your recent misses and aims to fill half of each skill’s target with combinations.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            if reserves.enabled {
                HStack {
                    Text("Ready per skill").font(.headline)
                    Spacer()
                    Picker("Ready per skill", selection: preset) {
                        ForEach([5, 10, 20], id: \.self) { count in Text("\(count)").tag(count) }
                        Text("Custom").tag(0)
                    }.labelsHidden().deskSegments().fixedSize()
                }
                if preset.wrappedValue == 0 {
                    VStack(spacing: 10) {
                        ForEach(ExampleSkill.allCases) { skill in
                            let count = reserves.target(for: skill)
                            HStack(spacing: 12) {
                                Text(skill.rawValue).frame(width: 112, alignment: .leading)
                                Slider(value: Binding(
                                    get: { Double(reserves.target(for: skill)) },
                                    set: { reserves.setTarget(Int($0.rounded()), for: skill) }
                                ), in: 0...50)
                                .accessibilityLabel("\(skill.rawValue) puzzle target")
                                .accessibilityValue(count == 0 ? "Off" : "\(count)")
                                Text(count == 0 ? "Off" : "\(count)").monospacedDigit()
                                    .foregroundStyle(count == 0 ? Desk.muted : Desk.accent)
                                    .frame(width: 28, alignment: .trailing)
                            }
                        }
                    }.padding(12).background(Desk.inset, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}
