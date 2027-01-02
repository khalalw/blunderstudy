import SwiftUI
import TrainerCore

struct ImportView: View {
    let batch: ImportBatch
    let library: Library
    var didImport: () -> Void = {}
    @State private var player = ""
    @State private var fixed = false
    @State private var side = BoardPerspective.white
    @State private var singleSide: BoardPerspective?
    @State private var confirmed = false
    @State private var analyze = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let archive = batch.games.first?.fromArchive == true
        let single = !archive && batch.games.count == 1 ? batch.games.first : nil
        let names = batch.names
        let lichess = batch.games.allSatisfy { $0.id.hasPrefix("lichess-") }
        let chess = archive || batch.games.allSatisfy { $0.id.hasPrefix("chesscom-") }
        let mixed = !lichess && !chess && batch.games.contains { $0.id.hasPrefix("lichess-") || $0.id.hasPrefix("chesscom-") }
        let lichessNames = library.lichessAccounts.map(\.username)
        let chessNames = library.chessAccounts.compactMap(\.username)
        let saved = Set(lichess ? lichessNames : chess ? chessNames : chessNames + lichessNames)
        let matches = names.filter { saved.contains($0.lowercased()) }
        let selection = selectedGames(single: single != nil)
        VStack(alignment: .leading, spacing: 12) {
            Text("Import completed games").font(.title2.bold())
            Text("New games  \(batch.games.count)   ·   Duplicates  \(batch.duplicates)   ·   Issues  \(batch.issues.count)")
                .foregroundStyle(.secondary)
            if !batch.games.isEmpty {
                Text("Which player are you?").font(.headline)
                if let single {
                    HStack {
                        playerButton(single.tags["White"], color: "White", side: .white)
                        playerButton(single.tags["Black"], color: "Black", side: .black)
                    }
                } else {
                    if archive {
                        Text("This local Chess.com archive is unverified. Confirm your username before importing.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        SegmentedChoice(title: "Match by", selection: $fixed,
                                        options: [("Username", false), ("Same color in every game", true)])
                    }
                    if fixed {
                        Picker("I played", selection: $side) {
                            Text("White").tag(BoardPerspective.white)
                            Text("Black").tag(BoardPerspective.black)
                        }
                    } else {
                        HStack {
                            TextField("Your PGN name or username", text: $player)
                            Menu("Players") {
                                if !matches.isEmpty {
                                    Section("Your accounts") {
                                        ForEach(matches, id: \.self) { value in
                                            Button(value) { player = value }
                                        }
                                    }
                                }
                                ForEach(Array(names.lazy.filter { !saved.contains($0.lowercased()) }.prefix(30)), id: \.self) { value in
                                    Button(value) { player = value }
                                }
                            }.fixedSize()
                        }
                    }
                    Text("\(selection.count) of \(batch.games.count) games match. Only matches will be imported.")
                        .foregroundStyle(.secondary)
                }
                Text("Your color stays at the bottom during practice and review.").foregroundStyle(.secondary)
                Toggle("Analyze imported games", isOn: $analyze)
                if analyze {
                    Text("Stockfish checks both sides while the app is open, including on battery. Pause or resume in Games.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("These are my completed games and the side is correct.", isOn: $confirmed)
            }
            if !batch.issues.isEmpty {
                ScrollView {
                    Text(batch.issues.joined(separator: "\n")).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 110)
            }
            if let error = library.problem { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Close") {
                    library.problem = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                if !batch.games.isEmpty {
                    Button(single == nil ? "Import \(selection.count)" : "Import game") {
                        library.confirmImport(selection, analyze: analyze)
                        if library.pending == nil { didImport() }
                    }
                    .disabled(!confirmed || selection.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(26).frame(width: 525)
        .onAppear {
            guard !mixed else { return }
            if matches.count == 1 {
                if single != nil { singleSide = batch.matching(matches[0], fallback: .white).first?.side }
                else { player = matches[0] }
            } else if single == nil && !archive && names.isEmpty {
                fixed = true
            }
        }
        .onChange(of: player) { _, _ in confirmed = false }
        .onChange(of: fixed) { _, _ in confirmed = false }
        .onChange(of: side) { _, _ in confirmed = false }
        .onChange(of: singleSide) { _, _ in confirmed = false }
    }

    private func selectedGames(single: Bool) -> [LibraryGame] {
        if single { return singleSide.map { batch.matching("", fallback: $0) } ?? [] }
        let name = player.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fixed || !name.isEmpty else { return [] }
        return batch.matching(fixed ? "" : name, fallback: side)
    }

    private func playerButton(_ name: String?, color: String, side: BoardPerspective) -> some View {
        let display = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = display.isEmpty || display == "?" ? color : "\(display) as \(color)"
        return Button { singleSide = side } label: {
            HStack(spacing: 5) {
                if singleSide == side { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(label).lineLimit(1).truncationMode(.middle)
            }
        }
        .buttonStyle(DeskButton(primary: singleSide == side, wide: true))
        .accessibilityAddTraits(singleSide == side ? .isSelected : [])
        .help(label)
    }
}
