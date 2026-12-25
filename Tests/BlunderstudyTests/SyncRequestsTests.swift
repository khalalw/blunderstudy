import Foundation
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct SyncRequestsTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func open() async -> Library {
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        return library
    }

    @Test func refreshChecksBothAccountsAndKeepsHistoryRequestsSeparate() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = await open()
        var requests = SyncRequests()
        let initial = requests
        #expect(library.saveLocalUsername("student"))
        requests.refresh(library)
        #expect(requests.chessCom.id == initial.chessCom.id)
        #expect(requests.lichess.id == initial.lichess.id)

        library.connectSync("student", authorizationConfirmed: true)
        library.connectLichess("practice", confirmed: true)
        library.syncState.nextCheck = .distantFuture
        library.syncState.lichess?.nextCheck = .distantFuture
        requests.refresh(library)
        #expect(requests.chessCom.id != initial.chessCom.id)
        #expect(requests.lichess.id != initial.lichess.id)
        #expect(requests.chessCom.generation == library.syncState.generation)
        #expect(requests.lichess.generation == library.lichessState?.generation)
        #expect(!requests.chessCom.all && !requests.lichess.all)

        let both = requests
        requests.refresh(library, historyFor: .lichess)
        #expect(requests.chessCom.id == both.chessCom.id)
        #expect(requests.lichess.id != both.lichess.id)
        #expect(requests.lichess.all)
        let historyID = requests.lichess.id
        let manual = requests.take(.lichess)
        #expect(manual.generation != nil && manual.all)
        #expect(requests.lichess.id == historyID)
        let restart = requests.take(.lichess)
        #expect(restart.generation == nil)
        #expect(requests.chessCom.generation != nil)
        requests.refresh(library)
        #expect(!requests.lichess.all)
    }

    @Test func refreshAllFindsLaterAccountsAndNamedHistoryStaysScoped() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = await open()
        try #require(library.addOfflineAccount("fileonly", lichess: false))
        for name in ["first", "second", "third"] {
            try #require(library.addChessAccount(name, authorizationConfirmed: true))
            try #require(library.addLichessAccount(name, confirmed: true))
        }
        try #require(library.setAccountPaused(true, username: "first", lichess: false, disconnect: true))
        try #require(library.setAccountPaused(true, username: "first", lichess: true))
        var requests = SyncRequests()
        requests.refresh(library)
        #expect(requests.chessCom.username == nil && requests.lichess.username == nil)
        #expect(requests.chessCom.generation == library.chessAccounts.first { $0.username == "second" }?.generation)
        #expect(requests.lichess.generation == library.lichessAccounts.first { $0.username == "second" }?.generation)
        let all = requests
        for name in ["first", "fileonly", "unknown", "invalid name", ""] {
            for provider in SyncProvider.allCases {
                requests.refresh(library, provider: provider, username: name, allHistory: true)
            }
        }
        #expect(requests.chessCom.id == all.chessCom.id && requests.lichess.id == all.lichess.id)

        requests.refresh(library, provider: .lichess, username: "  Third ", allHistory: true)
        #expect(requests.lichess.username == "third" && requests.lichess.all)
        #expect(requests.lichess.generation == library.lichessAccounts.last?.generation)
        #expect(requests.chessCom.id == all.chessCom.id)
        let targeted = requests
        requests.refresh(library, provider: .chessCom, username: "THIRD")
        #expect(requests.chessCom.username == "third" && !requests.chessCom.all)
        #expect(requests.chessCom.generation == library.chessAccounts.last?.generation)
        #expect(requests.lichess.id == targeted.lichess.id)

        try #require(library.removeAccount(username: "third", lichess: true))
        requests.refresh(library, provider: .lichess, username: "third")
        #expect(requests.lichess.id == targeted.lichess.id)
        try #require(library.addLichessAccount("third", confirmed: true))
        requests.refresh(library, provider: .lichess, username: "third")
        #expect(requests.lichess.generation != targeted.lichess.generation)
        #expect(!requests.lichess.all)
        requests.refresh(library)
        #expect(requests.chessCom.username == nil && requests.lichess.username == nil)
    }

    @Test func aProviderDelayBlocksOtherNamesAndSurvivesRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = await open()
        try #require(library.addChessAccount("first", authorizationConfirmed: true))
        try #require(library.addChessAccount("second", authorizationConfirmed: true))
        try #require(library.addLichessAccount("second", confirmed: true))
        let retry = Date.now.addingTimeInterval(300)
        library.syncState.failure = .limited
        library.syncState.nextCheck = retry
        var requests = SyncRequests()
        let initial = requests
        requests.refresh(library, provider: .chessCom, username: "second", allHistory: true)
        #expect(requests.chessCom.id == initial.chessCom.id)
        try #require(library.removeAccount(username: "first", lichess: false))
        requests.refresh(library, now: retry.addingTimeInterval(-1))
        #expect(requests.chessCom.id == initial.chessCom.id)
        #expect(requests.lichess.id != initial.lichess.id)
        requests.refresh(library, provider: .chessCom, username: "second", allHistory: true, now: retry)
        #expect(requests.chessCom.username == "second" && requests.chessCom.all)
    }

    @Test func unavailableProvidersDoNotRestartOrBlockEachOther() async {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = await open()
        library.connectSync("student", authorizationConfirmed: true)
        library.connectLichess("practice", confirmed: true)
        var requests = SyncRequests()
        let initial = requests
        library.syncState.failure = .limited
        let retry = Date.now.addingTimeInterval(600)
        library.syncState.nextCheck = retry
        requests.refresh(library, now: retry.addingTimeInterval(-1))
        #expect(requests.chessCom.id == initial.chessCom.id)
        #expect(requests.lichess.id != initial.lichess.id)

        let first = requests
        library.lichessProgress = "Checking…"
        requests.refresh(library, now: retry)
        #expect(requests.chessCom.id != first.chessCom.id)
        #expect(requests.lichess.id == first.lichess.id)
        library.lichessProgress = nil
        library.setLichessPaused(true)
        library.setSyncPaused(true, disconnect: true)
        let previous = requests
        requests.refresh(library, now: retry)
        #expect(requests.chessCom.id == previous.chessCom.id)
        #expect(requests.lichess.id == previous.lichess.id)
    }
}
