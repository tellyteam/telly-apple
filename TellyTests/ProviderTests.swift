import XCTest
@testable import Telly

final class XtreamTests: XCTestCase {
    func testServerAddresses() throws {
        XCTAssertEqual(try Xtream.serverURL("example.com:8080").absoluteString, "https://example.com:8080/")
        XCTAssertEqual(try Xtream.serverURL("http://example.com/ ").absoluteString, "http://example.com/")
        XCTAssertThrowsError(try Xtream.serverURL("ftp://x"))
    }

    func testStreamAndApiURLs() throws {
        let s = try Xtream.serverURL("https://tv.example")
        XCTAssertEqual(Xtream.streamURL(s, "series", "me", "p w", "12", "mkv"), "https://tv.example/series/me/p%20w/12.mkv")
        XCTAssertEqual(Xtream.apiURL(s, "me", "a b", action: "get_series").absoluteString,
                       "https://tv.example/player_api.php?username=me&password=a%20b&action=get_series")
    }

    func testASavedStreamAddressMovesToTheNewServerAndLogin() throws {
        let moved = try Xtream.serverURL("http://new.example:2095")
        XCTAssertEqual(Xtream.rebaseStreamURL("https://tv.example:8080/series/me/secret/201.mkv", server: moved, username: "me2", password: "pass2"),
                       "http://new.example:2095/series/me2/pass2/201.mkv")
        XCTAssertEqual(Xtream.rebaseStreamURL("https://tv.example:8080/live/me/secret/101.m3u8", server: moved, username: "me", password: "secret"),
                       "http://new.example:2095/live/me/secret/101.m3u8")
        // Moved from a server under a path, or onto one.
        XCTAssertEqual(Xtream.rebaseStreamURL("http://old.example/panel/movie/me/secret/55.mkv", server: try Xtream.serverURL("https://new.example/iptv"),
                                              username: "me", password: "secret"),
                       "https://new.example/iptv/movie/me/secret/55.mkv")
    }

    func testAMovedAddressIsExactlyWhatTheListsGive() throws {
        let server = try Xtream.serverURL("https://tv.example")
        let fresh = Xtream.streamURL(server, "series", "me", "p@ss/word", "201", "mkv")
        let old = Xtream.streamURL(try Xtream.serverURL("old.example"), "series", "me", "p@ss/word", "201", "mkv")
        XCTAssertEqual(Xtream.rebaseStreamURL(old, server: server, username: "me", password: "p@ss/word"), fresh)
        XCTAssertEqual(Xtream.streamPrefix(server, "series", "me", "p@ss/word") + "201.mkv", fresh)
        XCTAssertEqual(Playback.progressKey(Xtream.rebaseStreamURL(old, server: server, username: "me", password: "p@ss/word")), Playback.progressKey(fresh))
    }

    func testAddressesThatArentXtreamStreamsAreLeftAlone() throws {
        let server = try Xtream.serverURL("https://tv.example")
        let m3u = "http://cdn.example/hls/channel/index.m3u8"
        XCTAssertEqual(Xtream.rebaseStreamURL(m3u, server: server, username: "me", password: "secret"), m3u)
        XCTAssertEqual(Xtream.rebaseStreamURL("not a url", server: server, username: "me", password: "secret"), "not a url")
        XCTAssertEqual(Xtream.rebaseStreamURL("http://old.example/a.ts", server: server, username: "me", password: "secret"), "http://old.example/a.ts")
    }

    func testLenientCatalogues() throws {
        let s = try Xtream.serverURL("https://tv.example")
        let json = try JSONSerialization.jsonObject(with: Data(#"[{"stream_id":5,"name":" Film ","category_id":"1","container_extension":"mkv","added":"1700000000"},{"name":"no id"}]"#.utf8))
        let films = try Xtream.films(s, "u", "p", cats: ["1": "Action"], json)
        XCTAssertEqual(films.count, 1)
        XCTAssertEqual(films[0].id, "5")
        XCTAssertEqual(films[0].name, "Film")
        XCTAssertEqual(films[0].group, "Action")
        XCTAssertEqual(films[0].url, "https://tv.example/movie/u/p/5.mkv")
        XCTAssertEqual(films[0].added, 1_700_000_000)
        XCTAssertThrowsError(try Xtream.films(s, "u", "p", cats: [:], [String: Any]()))
    }

    func testSeasonsInOrder() throws {
        let s = try Xtream.serverURL("https://tv.example")
        let info = try JSONSerialization.jsonObject(with: Data(#"{"episodes":{"10":[{"id":"9","episode_num":1,"title":"Show - S10E01 - Pilot"}],"2":[{"id":"3","episode_num":"4"}]}}"#.utf8))
        let seasons = Xtream.seasons(s, "u", "p", info)
        XCTAssertEqual(seasons.map(\.name), ["Season 2", "Season 10"])
        XCTAssertEqual(seasons[1].episodes[0].name, "E1  Pilot")
        XCTAssertEqual(seasons[0].episodes[0].name, "E4")
    }

    func testBooleansAreNotNumbers() {
        XCTAssertNil(Xtream.str(true as NSNumber))
        XCTAssertEqual(Xtream.str(42 as NSNumber), "42")
    }
}

final class PlaybackTests: XCTestCase {
    func testProgressKeysDropTheLogin() {
        XCTAssertEqual(Playback.progressKey("https://tv.example/series/me/secret/12.mkv"), "series/12.mkv")
    }

    func testCreditsCountAsWatched() {
        // 40 minutes: the last 2 minutes (5%).
        XCTAssertTrue(Progress(position: 2_285_000, duration: 2_400_000).finished)
        XCTAssertFalse(Progress(position: 2_270_000, duration: 2_400_000).finished)
        XCTAssertEqual(Playback.resumePosition(Progress(position: 10_000, duration: 2_400_000)), 0)
        XCTAssertEqual(Playback.resumePosition(Progress(position: 90_000, duration: 2_400_000)), 90_000)
    }

    func testAFilmsCreditsCountFromTheLastTenPercent() throws {
        // A two-hour film stopped as its 8 min 38 s of credits start: watched, though an episode wouldn't be.
        XCTAssertTrue(Progress(position: 6_698_967, duration: 7_216_864, film: true).finished)
        XCTAssertFalse(Progress(position: 6_698_967, duration: 7_216_864).finished)
        XCTAssertEqual(Playback.resumePosition(Progress(position: 6_698_967, duration: 7_216_864, film: true)), 0)
        // Whether it's a film comes from the key, and isn't saved.
        let saved = try JSONEncoder().encode(Progress(position: 1, duration: 2, at: 3, film: true))
        XCTAssertEqual(try JSONDecoder().decode(Progress.self, from: saved), Progress(position: 1, duration: 2, at: 3))
        XCTAssertTrue(PlaybackRules.isFilm(progressKey: "movie/671895.vod"))
        XCTAssertFalse(PlaybackRules.isFilm(progressKey: "series/1234.mkv"))
    }

    func testM3U() {
        let channels = M3U.parse("#EXTM3U\n#EXTINF:-1 tvg-id=\"a\" tvg-logo=\"http://l\" group-title=\"News, UK\",BBC One\nhttp://s/1.ts\n#EXTINF:-1,Plain\n#EXTGRP:Misc\nhttp://s/2.ts\n")
        XCTAssertEqual(channels.map(\.name), ["BBC One", "Plain"])
        XCTAssertEqual(channels.map(\.group), ["News, UK", "Misc"])
        XCTAssertEqual(channels[0].epgId, "a")
    }
}

@MainActor
final class PlayerFailureTests: XCTestCase {
    func testExplainsWhatTheProviderAnswered() {
        XCTAssertTrue(PlayerController.explain(511).contains("VPN"))
        XCTAssertTrue(PlayerController.explain(403).contains("VPN"))
        XCTAssertTrue(PlayerController.explain(509).contains("another device"))
        XCTAssertTrue(PlayerController.explain(401).contains("login"))
        XCTAssertTrue(PlayerController.explain(nil).contains("internet"))
        XCTAssertTrue(PlayerController.explain(500).contains("won't play"))
    }

    func testCompactCataloguesRoundTripWithoutTheLogin() throws {
        let server = URL(string: "http://example.com:8080/")!
        let prefix = Xtream.streamPrefix(server, "movie", "user", "secret")
        let films = [ItemGroup(name: "New\nreleases", items: [
            Channel(id: "7", name: "A film\r\nwith a break", group: "New\nreleases", logo: "http://img/7.jpg", url: prefix + "7.mkv", added: 1_700_000_000),
            Channel(id: "8", name: "B", group: "New\nreleases", url: prefix + "8.mp4"),
        ])]
        let data = Compact.pack(films, fingerprint: "abc")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"), "the saved copy never holds the login")
        XCTAssertEqual(Compact.fingerprint(ofSaved: data), "abc")
        let back = try XCTUnwrap(Compact.unpackChannels(data, streamPrefix: prefix))
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(back[0].items.map(\.url), films[0].items.map(\.url))
        XCTAssertEqual(back[0].items[0].name, "A film with a break")
        XCTAssertEqual(back[0].items[0].added, 1_700_000_000)
        XCTAssertEqual(back[0].items[0].logo, "http://img/7.jpg")
        XCTAssertNil(back[0].items[1].logo)

        // The fingerprint is of the list: the same list stamps the same, a changed one differently.
        let stamped = Compact.stamp(Compact.pack(films, fingerprint: ""))
        XCTAssertEqual(Compact.fingerprint(ofSaved: stamped.data), stamped.fingerprint)
        XCTAssertEqual(Compact.stamp(Compact.pack(films, fingerprint: "")).fingerprint, stamped.fingerprint)
        var renamed = films
        renamed[0].items[1].name = "C"
        XCTAssertNotEqual(Compact.stamp(Compact.pack(renamed, fingerprint: "")).fingerprint, stamped.fingerprint)
        XCTAssertEqual(Compact.unpackChannels(stamped.data, streamPrefix: prefix)?[0].items.map(\.id), ["7", "8"])

        let series = [ItemGroup(name: "Drama", items: [Series(id: "9", name: "S", group: "Drama", cover: "c", plot: "p", added: 5)])]
        let s = try XCTUnwrap(Compact.unpackSeries(Compact.pack(series, fingerprint: "f")))
        XCTAssertEqual(s[0].items[0].name, "S")
        XCTAssertNil(s[0].items[0].plot, "plots aren't kept: the series' page fetches its own")
        // An older version's copy still loads, but its fingerprint never matches, so it's rewritten.
        let older = Data("telly-compact 1\u{1F}abc\n\u{1E}G\n1\u{1F}N\u{1F}\u{1F}\u{1F}\u{1F}ts\n".utf8)
        XCTAssertEqual(Compact.unpackChannels(older, streamPrefix: prefix)?.first?.items.first?.id, "1")
        XCTAssertNil(Compact.fingerprint(ofSaved: older))
        XCTAssertNil(Compact.unpackChannels(Data("[]".utf8), streamPrefix: prefix))
    }
}
