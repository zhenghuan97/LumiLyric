import AppKit
import XCTest
@testable import LumiLyricCore

final class QuotesAndLoopTests: XCTestCase {
    func testSavedQuoteFormattedCopyHandlesTranslationAndAttribution() {
        let quote = SavedLyricQuote(
            text: "City lights dissolve into the tide",
            translation: "城市灯火融进夜色潮汐",
            trackTitle: "Midnight Drift",
            artist: "Lumi Band"
        )
        XCTAssertEqual(
            quote.formattedCopy(includeAttribution: false),
            "City lights dissolve into the tide\n城市灯火融进夜色潮汐"
        )
        XCTAssertEqual(
            quote.formattedCopy(includeAttribution: true),
            "City lights dissolve into the tide\n城市灯火融进夜色潮汐\n—— Lumi Band《Midnight Drift》"
        )
    }

    @MainActor
    func testQuotesStorePersistsDeduplicatesSearchesAndDeletes() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("lumilyric-quotes-test-\(UUID().uuidString)")
        let fileURL = tmpDir.appendingPathComponent("quotes.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LyricQuotesStore(storageURL: fileURL)
        XCTAssertTrue(store.quotes.isEmpty)

        XCTAssertTrue(store.add(
            text: "Stay with me until the dawn",
            translation: "陪我直到黎明",
            trackTitle: "Midnight Drift",
            artist: "Lumi"
        ))
        // Duplicate (case-insensitive) should be ignored
        XCTAssertFalse(store.add(
            text: "  stay with me until the dawn ",
            translation: "陪我直到黎明",
            trackTitle: "midnight drift",
            artist: "lumi"
        ))
        XCTAssertEqual(store.quotes.count, 1)

        XCTAssertTrue(store.add(
            text: "星光洒满窗台",
            trackTitle: "晚风",
            artist: "林夕"
        ))
        XCTAssertEqual(store.quotes.count, 2)
        XCTAssertEqual(store.quotes.first?.text, "星光洒满窗台")

        // Filtering across text, translation, artist
        XCTAssertEqual(store.filtered(query: "黎明").count, 1)
        XCTAssertEqual(store.filtered(query: "林夕").count, 1)
        XCTAssertEqual(store.filtered(query: "不存在").count, 0)

        // Reload from disk verifies persistence
        let reloaded = LyricQuotesStore(storageURL: fileURL)
        XCTAssertEqual(reloaded.quotes.count, 2)
        XCTAssertTrue(reloaded.contains(text: "星光洒满窗台", trackTitle: "晚风", artist: "林夕"))

        if let firstID = reloaded.quotes.first?.id {
            reloaded.remove(id: firstID)
        }
        XCTAssertEqual(reloaded.quotes.count, 1)
    }

    @MainActor
    func testFailedWriteDoesNotPublishUnpersistedQuotesOrReportSuccess() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file)
        let store = LyricQuotesStore(storageURL: file.appendingPathComponent("quotes.json"))
        XCTAssertFalse(store.add(text: "Line", trackTitle: "Title", artist: "Artist"))
        XCTAssertTrue(store.quotes.isEmpty)
        let model = LyricsViewModel(quotesStore: store, statsStore: temporaryStatsStore())
        defer { model.stop() }
        XCTAssertFalse(model.saveQuote(line: LyricLine(startTime: 1, endTime: 2, text: "Line")))
        XCTAssertTrue(model.statusMessage?.contains("保存失败") == true)
        XCTAssertTrue(store.quotes.isEmpty)
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(store.add(text: "Line", trackTitle: "Title", artist: "Artist"))
        XCTAssertNil(store.saveError)
        try FileManager.default.removeItem(at: file)
        try Data().write(to: file)
        store.removeAll()
        XCTAssertEqual(store.quotes.count, 1)
        XCTAssertNotNil(store.saveError)
    }

    func testSingleLineLoopPolicyWrapsOnlyWhenPlayingAndPastDebounce() {
        let line = LyricLine(startTime: 10.0, endTime: 14.0, text: "Test line")
        XCTAssertFalse(SingleLineLoopPolicy.shouldWrap(effectivePosition: 12.0, line: line, isPlaying: true, sinceLastWrap: 2.0))
        XCTAssertFalse(SingleLineLoopPolicy.shouldWrap(effectivePosition: 14.0, line: line, isPlaying: false, sinceLastWrap: 2.0))
        XCTAssertFalse(SingleLineLoopPolicy.shouldWrap(effectivePosition: 14.0, line: line, isPlaying: true, sinceLastWrap: 0.2))
        XCTAssertTrue(SingleLineLoopPolicy.shouldWrap(effectivePosition: 13.95, line: line, isPlaying: true, sinceLastWrap: 1.0))
    }

    @MainActor
    func testViewModelSingleLineLoopWrapsAndClearsOnTrackChange() {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("lumilyric-vm-quotes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let vm = LyricsViewModel(
            quotesStore: LyricQuotesStore(storageURL: tmpFile),
            statsStore: temporaryStatsStore()
        )
        vm.isDemoMode = true

        let targetLine = LyricLine(startTime: 10.0, endTime: 14.0, text: "Repeat this line", translation: "循环这一句")
        vm.toggleLoop(line: targetLine)
        XCTAssertEqual(vm.loopingLine?.id, targetLine.id)

        // Save quote & copy
        XCTAssertTrue(vm.saveQuote(line: targetLine))
        XCTAssertTrue(vm.isQuoteSaved(line: targetLine))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copied = vm.copyLyricLine(targetLine, includeAttribution: true, pasteboard: board)
        XCTAssertNotNil(copied)
        XCTAssertTrue(copied?.contains("Repeat this line") == true)

        // Simulate playback crossing line end after debounce
        vm.seek(to: 14.1)
        vm.checkSingleLineLoop(at: CACurrentMediaTime() + 1.0)
        XCTAssertLessThan(vm.rawPosition(at: CACurrentMediaTime()), 11.5)

        // Switching mode / track clears loop
        vm.isDemoMode = false
        XCTAssertNil(vm.loopingLine)
        vm.stop()
    }
}
