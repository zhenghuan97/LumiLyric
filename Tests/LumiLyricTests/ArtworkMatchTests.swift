import Foundation
import XCTest
@testable import LumiLyricCore

final class ArtworkMatchTests: XCTestCase {
    private let cover = URL(string: "https://p1.music.126.net/cover.jpg")!

    func testTraditionalChineseStageNamesPinyinAndVersionSuffixes() {
        for (title, artist, localizedTitle, localizedArtist) in [
            ("浮夸", "陈奕迅", "浮誇 (Live)", "Eason Chan"),
            ("我不难过（现场）", "李荣浩", "我不難過", "Li Ronghao"),
            ("晴天 [伴奏]", "周杰伦", "晴天 (Remastered)", "Jay Chou"),
            ("四面楚歌 (feat. Guest)", "周杰伦", "四面楚歌", "周杰倫"),
            ("大鱼", "周深", "大魚 (2020 Remastered)", "Zhou Shen")
        ] {
            let track = TrackInfo(id: "test", title: title, artist: artist, album: "", duration: 0)
            let match = ArtworkMatch(title: localizedTitle, artist: localizedArtist, album: "Other", url: cover)
            XCTAssertEqual(ArtworkMatch.best(in: [match], for: track), cover, localizedTitle)
        }
        XCTAssertNotEqual(ArtworkMatch.normalized("Song (Part Two)"), ArtworkMatch.normalized("Song"))
    }

    func testMultipleArtistsAreOrderIndependentAndMissingPerformersAreRejected() {
        let target = ArtworkMatch.artists("陈奕迅 / 周杰伦、李荣浩")
        XCTAssertEqual(ArtworkMatch.artists("Jay Chou & 李榮浩, 陳奕迅"), target)
        XCTAssertEqual(ArtworkMatch.artists("李荣浩 feat. 周杰倫 / Eason Chan"), target)
        XCTAssertNotEqual(ArtworkMatch.artists("李荣浩 / Eason Chan"), target)
    }

    func testRejectsCoversAndPrefersCorrectEditionWhenSongNamesRepeat() {
        let track = TrackInfo(id: "test", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 270)
        let wrong = URL(string: "https://p1.music.126.net/wrong.jpg")!
        let covers = [
            ArtworkMatch(title: "晴天", artist: "舟子", album: "晴天", url: wrong, duration: 270),
            ArtworkMatch(title: "晴天", artist: "Jay", album: "晴天", url: wrong, duration: 112),
            ArtworkMatch(title: "晴天", artist: "其他歌手", album: "叶惠美", url: wrong, duration: 270),
            ArtworkMatch(title: "晴天", artist: "Cover Band", album: "叶惠美", url: wrong, duration: 270),
            ArtworkMatch(title: "晴", artist: "周杰倫", album: "晴天", url: wrong),
            ArtworkMatch(title: "当天", artist: "Jay Chou", album: "", url: wrong)
        ]
        XCTAssertNil(ArtworkMatch.best(in: covers, for: track))
        let live = ArtworkMatch(title: "晴天 (Live)", artist: "周杰倫", album: "演唱会", url: wrong, duration: 250)
        let studio = ArtworkMatch(title: "晴天", artist: "Jay Chou", album: "葉惠美", url: cover, duration: 269.75)
        XCTAssertEqual(ArtworkMatch.best(in: covers + [live, studio], for: track), cover)
        let stageName = ArtworkMatch(title: "浮誇", artist: "Localized Name", album: "U87", url: cover, duration: 284)
        let localized = TrackInfo(id: "test", title: "浮夸", artist: "本名", album: "U87", duration: 283)
        XCTAssertEqual(ArtworkMatch.best(in: [stageName], for: localized), cover)
    }

    func testITunesUsesTrackTimeMillisToResolveEditions() {
        let track = TrackInfo(id: "test", title: "浮夸", artist: "陈奕迅", album: "", duration: 284)
        let json = #"""
        {"results":[
          {"trackName":"浮誇","artistName":"Eason Chan","trackTimeMillis":350000,"artworkUrl100":"https://is1.mzstatic.com/1/100x100bb.jpg"},
          {"trackName":"浮誇","artistName":"陳奕迅","trackTimeMillis":283500,"artworkUrl100":"https://is1.mzstatic.com/2/100x100bb.jpg"}
        ]}
        """#
        XCTAssertEqual(ArtworkMatch.itunesURL(Data(json.utf8), for: track)?.path, "/2/600x600bb.jpg")
    }

    func testMediaRemoteChecksOwnerBeforeRetrievingItemAndNormalizesMetadata() throws {
        let script = NetEaseMediaRemote.streamScript
        let check = try XCTUnwrap(script.range(of: "bundle !== argv[1]"))
        let read = try XCTUnwrap(script.range(of: "R.localNowPlayingItem"))
        XCTAssertLessThan(check.lowerBound, read.lowerBound)
        let data = Data("cover".utf8)
        for source in MusicPlayerSource.allCases {
            let track = TrackInfo(id: "1", title: "浮夸", artist: "陈奕迅", album: "专辑", duration: 284, source: source)
            var item = ["bundle": source.bundleIdentifier, "title": "浮誇（現場）", "artist": "陳奕迅",
                        "album": "專輯 (Remastered)", "artwork": data.base64EncodedString()]
            XCTAssertEqual(ArtworkLoader.mediaRemoteData(try JSONEncoder().encode(item), for: track), data)
            item["album"] = "完全不同"
            XCTAssertNil(ArtworkLoader.mediaRemoteData(try JSONEncoder().encode(item), for: track))
            item["album"] = nil
            item["artwork"] = nil
            XCTAssertNil(ArtworkLoader.mediaRemoteData(try JSONEncoder().encode(item), for: track))
        }
    }
}
