import Foundation
import Testing
@testable import Blunderstudy

struct SettingsTopicTests {
    @Test func hardwareRequiresAnOptInUnlessAlreadyConfigured() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!ChessnutPreference.enabled(in: defaults))
        defaults.set(true, forKey: "trainingChessnut")
        #expect(ChessnutPreference.enabled(in: defaults))
        defaults.set(false, forKey: ChessnutPreference.key)
        #expect(!ChessnutPreference.enabled(in: defaults))
        defaults.set(true, forKey: ChessnutPreference.key)
        #expect(ChessnutPreference.enabled(in: defaults))
        #expect(SettingsTopic.matches("bluetooth") == [.chessnut])
        #expect(SettingsTopic.matches("chessnut").first?.pane == .board)
    }

    @Test func labelsAndTabsFindTheirControls() {
        for topic in SettingsTopic.allCases {
            #expect(SettingsTopic.matches(topic.title).contains(topic))
            #expect(SettingsTopic.matches(topic.pane.title).contains(topic))
        }
        #expect(SettingsTopic.matches("target per skill") == [.reserves])
        #expect(SettingsTopic.matches("ready per skill") == [.reserves])
        #expect(SettingsTopic.matches("username") == [.chessCom, .lichess])
        #expect(SettingsTopic.matches("chesscom sync") == [.chessCom])
        #expect(SettingsTopic.matches("board dark") == [.appearance])
        #expect(SettingsTopic.matches("replay") == [.replay])
        #expect(SettingsTopic.matches("click only") == [.pieceMovement])
        #expect(SettingsTopic.matches("drag pieces") == [.pieceMovement])
        #expect(SettingsTopic.matches("delete backups") == [.storage])
        #expect(SettingsTopic.matches("analysis trust") == [.stockfish])
        #expect(SettingsTopic.matches("training rating") == [.range])
        #expect(SettingsTopic.matches(".csv.zst") == [.puzzles])
        #expect(SettingsTopic.matches("download collections") == [.referenceGames])
        #expect(SettingsTopic.matches("resources stockfish") == [.installStockfish])
        #expect(SettingsTopic.matches("check stockfish") == [.installStockfish])
        #expect(SettingsTopic.matches("stockfish disconnect") == [.installStockfish])
    }

    @Test func matchesPartialTermsInAnyOrderAcrossLabelsAndOptions() {
        #expect(SettingsTopic.matches("  Staun  MODÉRN\n") == [.pieces])
        #expect(SettingsTopic.matches("squares ZELL") == [.pieces])
        #expect(SettingsTopic.matches("séafo highlight") == [.arrows])
        #expect(SettingsTopic.matches("lines inter") == [.interactive])
        #expect(SettingsTopic.matches("rating arrow").isEmpty)
        #expect(SettingsTopic.matches(" \t\n").isEmpty)
    }

    @Test func labelsComeBeforeRelatedSettingsInTabOrder() {
        #expect(SettingsTopic.matches("puzzle").prefix(3) == [.reserves, .range, .puzzles])
        #expect(SettingsTopic.matches("stockfish").prefix(2) == [.stockfish, .installStockfish])
        #expect(SettingsTopic.matches("hash mem") == [.automatic, .interactive])
        #expect(SettingsTopic.matches("local workers") == [.automatic])
        #expect(SettingsTopic.matches("public puzzle scans") == [.worker])
        #expect(SettingsTopic.matches("tablebase") == [.syzygy])
    }
}
