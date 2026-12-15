import XCTest
@testable import LumiLyricCore

extension XCTestCase {
    /// Use a separate, initially absent database for every model, even in UI-only tests.
    @MainActor
    func temporaryStatsStore(calendar: Calendar = .current) -> ListeningStatsStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumiLyric-stats-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        return ListeningStatsStore(
            storageURL: directory.appendingPathComponent(ListeningStatsStore.defaultFileName),
            calendar: calendar
        )
    }
}
