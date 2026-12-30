import Foundation
import TrainerCore

enum SettingsTopic: CaseIterable, Hashable, Identifiable {
    case chessCom, lichess
    case pieces, pieceMovement, arrows, coordinates, appearance, replay, chessnut, evaluationBar, moveSounds
    case stockfish, worker, automatic, interactive
    case reserves, range, confidence
    case storage
    case updates, installStockfish, maia, syzygy, referenceGames, puzzles

    var id: Self { self }

    var pane: SettingsPane {
        switch self {
        case .chessCom, .lichess: .accounts
        case .pieces, .pieceMovement, .arrows, .coordinates, .appearance, .replay, .chessnut, .evaluationBar, .moveSounds: .board
        case .stockfish, .worker, .automatic, .interactive: .analysis
        case .reserves, .range, .confidence: .training
        case .storage: .storage
        case .updates, .installStockfish, .maia, .syzygy, .referenceGames, .puzzles: .resources
        }
    }

    var title: String {
        switch self {
        case .chessCom: "Chess.com"
        case .lichess: "Lichess"
        case .pieces: "Pieces and squares"
        case .pieceMovement: "Move pieces"
        case .arrows: "Arrow color"
        case .coordinates: "Coordinates"
        case .appearance: "Appearance"
        case .replay: "Replay speed"
        case .chessnut: "Chessnut"
        case .evaluationBar: "Evaluation bar"
        case .moveSounds: "Move sounds"
        case .stockfish: "Stockfish on this Mac"
        case .worker: "Private worker"
        case .automatic: "Automatic analysis"
        case .interactive: "Interactive analysis"
        case .reserves: "Automatic puzzle preparation"
        case .range: "Lichess puzzle range"
        case .confidence: "Move confidence"
        case .storage: "Storage"
        case .updates: "Updates"
        case .installStockfish: "Stockfish"
        case .maia: "Maia-3 5M"
        case .syzygy: "Syzygy endgames"
        case .referenceGames: "Lichess reference games"
        case .puzzles: "Lichess puzzles"
        }
    }

    private var keywords: [String] {
        switch self {
        case .chessCom, .lichess:
            ["sync games add username import history offline refresh pause disconnect remove profile",
             self == .chessCom ? "chesscom" : "lichess.org"]
        case .chessnut: ["enable disable physical board pro bluetooth hardware eboard device"]
        case .pieces:
            ["sets styles themes colors textures"]
                + PieceSet.allCases.map(\.rawValue) + BoardTheme.allCases.map(\.rawValue)
        case .pieceMovement: ["movement input mouse trackpad drag and drop"] + PieceMovement.allCases.map(\.rawValue)
        case .arrows:
            ["arrows square highlights annotations drawing marks auto"] + BoardAnnotations.Ink.allCases.map(\.rawValue)
        case .moveSounds: ["audio mute capture castle sparring replay"]
        case .evaluationBar: ["score white advantage analyze review"]
        case .coordinates: ["labels ranks files numbers letters inside outside"]
        case .appearance: ["window system light dark mode theme"]
        case .replay: ["animation reduce motion moves"] + ReplaySpeed.allCases.map(\.rawValue)
        case .stockfish: ["local engine choose executable manage trust reconnect run once disconnect forget"]
        case .worker:
            ["remote SSH server network configuration choose change auto-reconnect",
             "connection & privacy public puzzle scans use this Mac"]
        case .automatic, .interactive:
            ["stockfish engine advanced preset reset search nodes hash memory",
             self == .automatic ? "background local workers discovery" : "explore CPU threads candidate lines multipv"]
                + AnalysisProfile.Preset.allCases.map(\.rawValue)
        case .reserves:
            ["unfamiliar puzzles reserves ready per skill custom targets combinations"]
                + ExampleSkill.allCases.map(\.rawValue)
        case .range: ["CSV puzzles ratings minimum maximum difficulty reset"]
        case .confidence:
            ["edit rates frequency ask predicted reply calculation"] + TrainingMode.allCases.map(\.rawValue)
        case .storage:
            ["library disk space history cleanup compact delete backups files caches indexes references endgame tables tools other",
             "back up encrypted password restore export transfer move new Mac migration .blunderstudy"]
        case .updates: ["check for new versions once a day daily automatic GitHub releases"]
        case .installStockfish: [AppPaths.includesEngines ? "included engine manage" : "install setup engine Homebrew terminal copy"]
        case .maia: ["maia3 test model sparring opponent human moves Core ML repair", AppPaths.includesEngines ? "included" : "install download"]
        case .syzygy: ["tablebases tables endings download install verify local folder"]
        case .referenceGames: ["open import PGN download collections database"]
        case .puzzles: ["open import resume CSV .csv.zst compressed download database"]
        }
    }

    static func matches(_ query: String) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return [] }
        var titles: [Self] = []
        var related: [Self] = []
        for topic in allCases {
            if terms.allSatisfy(topic.title.localizedStandardContains) {
                titles.append(topic)
            } else {
                let text = ([topic.title, topic.pane.title] + topic.keywords).joined(separator: " ")
                if terms.allSatisfy(text.localizedStandardContains) { related.append(topic) }
            }
        }
        return titles + related
    }
}
