/// A private worker has released its slot. Validate the returned evidence
/// before accepting its provenance or requesting a fresh local comparison.
@MainActor
struct WorkerReview {
    nonisolated static let verification = " · verified locally"
    let assessment: Assessment
    let source: String

    func verifiedSource(for decision: Decision?, current: () -> Bool, onConfirmation: () -> Void,
                        compareLocally: () async throws -> Assessment) async throws -> String {
        if let decision {
            guard decision.validate(assessment, for: decision.example), assessment.material?.current == true else {
                throw EngineProbe.Failure.invalidResponse
            }
        }
        guard assessment.requiresMissConfirmation else { return source }
        onConfirmation()
        let local = try await confirm(current: current, compareLocally: compareLocally)
        guard local == assessment else { throw EngineProbe.Failure.invalidResponse }
        return source + Self.verification
    }

    private func confirm(current: () -> Bool, compareLocally: () async throws -> Assessment) async throws -> Assessment {
        var retried = false
        while !Task.isCancelled, current() {
            do {
                return try await compareLocally()
            } catch let failure as EngineProbe.Failure
                where !retried && (failure == .timedOut || failure == .disconnected) {
                // Keep the original reservation and retry only the Mac search.
                retried = true
                try await Task.sleep(for: .seconds(1))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LocalEngine.LocalConfirmationFailure(cause: error)
            }
        }
        throw CancellationError()
    }
}
