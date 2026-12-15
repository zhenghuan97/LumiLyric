import XCTest
@testable import LumiLyricCore

final class LRCParserTests: XCTestCase {
    func testStandardLRCAndMetadataOffset() {
        let lrc = """
        [ti:Starlight]
        [ar:Test Artist]
        [offset:+250]
        [00:10.00]First line
        [00:14.500]Second line
        [01:02.25]Third line
        """

        let result = LRCParser.parseLRC(lrc, trackDuration: 90)
        XCTAssertTrue(result.isSynced)
        XCTAssertEqual(result.offsetSeconds, 0.25, accuracy: 0.001)
        XCTAssertEqual(result.lines.count, 3)

        XCTAssertEqual(result.lines[0].text, "First line")
        XCTAssertEqual(result.lines[0].startTime, 10.25, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].endTime, 14.75, accuracy: 0.001)

        XCTAssertEqual(result.lines[1].text, "Second line")
        XCTAssertEqual(result.lines[1].startTime, 14.75, accuracy: 0.001)
        XCTAssertEqual(result.lines[1].endTime, 62.50, accuracy: 0.001)

        XCTAssertEqual(result.lines[2].text, "Third line")
        XCTAssertEqual(result.lines[2].startTime, 62.50, accuracy: 0.001)
    }

    func testMultiTimestampExpansionAndSorting() {
        let lrc = """
        [00:20.00][01:10.50]Repeated chorus line
        [00:05.00]Opening verse
        """

        let result = LRCParser.parseLRC(lrc)
        XCTAssertEqual(result.lines.count, 3)
        XCTAssertEqual(result.lines[0].text, "Opening verse")
        XCTAssertEqual(result.lines[0].startTime, 5.0, accuracy: 0.001)
        XCTAssertEqual(result.lines[1].text, "Repeated chorus line")
        XCTAssertEqual(result.lines[1].startTime, 20.0, accuracy: 0.001)
        XCTAssertEqual(result.lines[2].text, "Repeated chorus line")
        XCTAssertEqual(result.lines[2].startTime, 70.5, accuracy: 0.001)
    }

    func testEnhancedWordLevelLRC() {
        let enhanced = """
        [00:12.00]<00:12.00>Hello <00:12.40>world <00:12.90>tonight
        [00:15.00]<00:15.00>Shining <00:15.60>bright
        """

        let result = LRCParser.parseLRC(enhanced)
        XCTAssertEqual(result.lines.count, 2)
        XCTAssertTrue(result.lines[0].hasWordTiming)
        XCTAssertEqual(result.lines[0].text, "Hello world tonight")
        XCTAssertEqual(result.lines[0].words.count, 3)
        XCTAssertEqual(result.lines[0].words[0].text, "Hello ")
        XCTAssertEqual(result.lines[0].words[0].startTime, 12.0, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].words[0].duration, 0.4, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].words[1].text, "world ")
        XCTAssertEqual(result.lines[0].words[1].duration, 0.5, accuracy: 0.001)
    }

    func testNetEaseYRCFormatAndJsonMetadataSkipping() {
        let yrc = """
        {"t":0,"c":[{"tx":"作词: 某人"}]}
        [12340,2200](12340,400,0)星(12740,500,0)光(13240,600,0)闪(13840,700,0)耀
        [15000,1800](15000,600,0)夜(15600,600,0)空(16200,600,0)中
        """

        XCTAssertTrue(LRCParser.looksLikeYRC(yrc))
        let result = LRCParser.parseYRC(yrc)
        XCTAssertTrue(result.isSynced)
        XCTAssertEqual(result.lines.count, 2)
        XCTAssertEqual(result.lines[0].text, "星光闪耀")
        XCTAssertEqual(result.lines[0].startTime, 12.34, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].words.count, 4)
        XCTAssertEqual(result.lines[0].words[1].text, "光")
        XCTAssertEqual(result.lines[0].words[1].startTime, 12.74, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].words[1].duration, 0.50, accuracy: 0.001)
    }

    func testBilingualTranslationMergeWithinTolerance() {
        let main = """
        [00:10.00]When midnight settles
        [00:14.50]Every melody glows
        [00:20.00]Untranslated line
        """
        let trans = """
        [00:10.18]当夜色轻轻落定
        [00:14.35]每段旋律都在发光
        [00:25.00]超出容差的译文
        """

        let doc = LRCParser.parse(mainContent: main, translationContent: trans, trackKey: "k", source: .netease)
        XCTAssertEqual(doc.lines.count, 3)
        XCTAssertEqual(doc.lines[0].translation, "当夜色轻轻落定")
        XCTAssertEqual(doc.lines[1].translation, "每段旋律都在发光")
        XCTAssertNil(doc.lines[2].translation)
        XCTAssertTrue(doc.hasTranslation)
    }

    func testBOMStrippingAndPlainTextNoFakeTimestamps() {
        let bomPlain = "\u{FEFF}[ar:Someone]\n\u{FEFF}第一句歌词\n第二句歌词"
        let doc = LRCParser.parse(mainContent: bomPlain, trackKey: "bom", source: .local, trackDuration: 200)

        XCTAssertFalse(doc.isSynced)
        XCTAssertEqual(doc.lines.count, 2)
        XCTAssertEqual(doc.lines[0].text, "第一句歌词")
        XCTAssertFalse(doc.lines[0].text.contains("\u{FEFF}"))
        XCTAssertEqual(doc.lines[0].startTime, 0, accuracy: 0.001)
        XCTAssertEqual(doc.lines[1].startTime, 0, accuracy: 0.001)
    }

    func testEnhancedLRCPreservesLeadingPrefixBeforeFirstAngleTag() {
        let line = "[00:10.00]Intro <00:10.50>Hello <00:11.00>world"
        let result = LRCParser.parseLRC(line)

        XCTAssertEqual(result.lines.count, 1)
        XCTAssertEqual(result.lines[0].text, "Intro Hello world")
        XCTAssertEqual(result.lines[0].words.count, 3)
        XCTAssertEqual(result.lines[0].words[0].text, "Intro ")
        XCTAssertEqual(result.lines[0].words[0].startTime, 10.0, accuracy: 0.001)
        XCTAssertEqual(result.lines[0].words[0].duration, 0.5, accuracy: 0.001)
    }

    func testYRCLastLineClampsToTrackDuration() {
        let yrc = """
        [10000,3000](10000,1500,0)First(11500,1500,0)Line
        [17000,5000](17000,2500,0)Last(19500,2500,0)Line
        """
        let result = LRCParser.parseYRC(yrc, trackDuration: 18.0)

        XCTAssertEqual(result.lines.count, 2)
        XCTAssertEqual(result.lines[1].endTime, 18.0, accuracy: 0.001)
    }

    func testPlainUnsyncedTranslationIsIgnored() {
        let main = """
        [00:00.00]First line
        [00:10.00]Second line
        """
        let plainTrans = """
        无时间戳第一行
        无时间戳第二行
        """
        let doc = LRCParser.parse(mainContent: main, translationContent: plainTrans, trackKey: "k", source: .netease)

        XCTAssertTrue(doc.isSynced)
        XCTAssertNil(doc.lines[0].translation)
        XCTAssertNil(doc.lines[1].translation)
    }
}
