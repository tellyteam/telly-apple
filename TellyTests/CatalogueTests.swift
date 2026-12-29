import CoreGraphics
import ImageIO
import XCTest
@testable import Telly

/** Search, starred categories and channel logos. */
final class CatalogueTests: XCTestCase {
    private func film(_ id: String, _ name: String, added: Double = 0) -> Channel {
        Channel(id: id, name: name, group: "", logo: nil, url: "", added: added)
    }

    private func names(_ query: String, _ c: Catalogue<Channel>) -> [String] { c.search(query).map(\.name) }

    func testSearchFindsWordsInAnyOrder() {
        let c = Catalogue([ItemGroup(name: "A", items: [film("1", "EN - The Office (US)"), film("2", "Officer Down"), film("3", "Pokémon the Movie")])])
        XCTAssertEqual(names("office the", c), ["EN - The Office (US)"])
        XCTAssertEqual(names("the  office ", c), ["EN - The Office (US)"], "stray spaces don't matter")
        XCTAssertEqual(names("movie pokemon", c), ["Pokémon the Movie"], "nor accents")
        XCTAssertEqual(names("office zebra", c), [], "every word has to be there")
        XCTAssertEqual(names("   ", c), [])
        XCTAssertEqual(c.filter("office the", in: nil).map(\.id), ["1"])
        XCTAssertEqual(c.filter("office the", in: c.all).map(\.id), ["1"], "the same within one category")
    }

    func testSearchPutsNamesAsTypedFirst() {
        let c = Catalogue([ItemGroup(name: "A", items: [film("1", "Man of Iron"), film("2", "Environmental"), film("3", "Iron Man")])])
        XCTAssertEqual(names("iron man", c), ["Iron Man", "Man of Iron"])
        XCTAssertEqual(names("iron", c), ["Man of Iron", "Iron Man", "Environmental"])
        XCTAssertEqual(c.search("iron", limit: 1).count, 1)
    }

    func testNewestFromStarredCategories() {
        let c = Catalogue([ItemGroup(name: "A", items: [film("1", "a", added: 5), film("2", "b", added: 1)]),
                           ItemGroup(name: "B", items: [film("3", "c", added: 9)]),
                           ItemGroup(name: "C", items: [film("1", "a", added: 5), film("4", "d", added: 3)]),
                           ItemGroup(name: "Undated", items: [film("5", "e")])])
        XCTAssertEqual(c.newest.map(\.id), ["3", "1", "4", "2"])
        XCTAssertEqual(c.newest(in: ["A", "C"])?.map(\.id), ["1", "4", "2"], "each once, newest first")
        XCTAssertNil(c.newest(in: []), "nothing starred")
        XCTAssertNil(c.newest(in: ["Undated"]), "nothing with a date")
        XCTAssertNil(c.newest(in: ["Gone"]), "a category the provider no longer has")
    }

    @MainActor func testStarredCategoriesComeFirst() {
        let app = AppModel()
        let options = [CategoryOption(id: "all", name: "All"), CategoryOption(id: "A", name: "A", kind: .film),
                       CategoryOption(id: "B", name: "B", kind: .film), CategoryOption(id: "C", name: "C", kind: .film)]
        app.toggleStar(.film, "C")
        app.toggleStar(.series, "B")
        XCTAssertEqual(app.starredFirst(options).map(\.id), ["all", "C", "A", "B"], "a series category's star isn't a film's")
        app.toggleStar(.film, "C")
        XCTAssertEqual(app.starredFirst(options).map(\.id), ["all", "A", "B", "C"])
    }

    func testDarkLogosGetALightTile() {
        func logo(ink: CGFloat, clear: Bool) -> ArtCache.Logo {
            let c = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: ink, green: ink, blue: ink, alpha: 1))
            c.fill(clear ? CGRect(x: 30, y: 20, width: 40, height: 20) : CGRect(x: 0, y: 0, width: 100, height: 60))
            return ArtCache.Logo(c.makeImage()!)
        }
        XCTAssertTrue(logo(ink: 0, clear: true).dark)
        XCTAssertFalse(logo(ink: 1, clear: true).dark, "white ink reads on the slate")
        XCTAssertFalse(logo(ink: 0, clear: false).dark, "a dark picture has its own background")
        XCTAssertFalse(logo(ink: 0, clear: false).seeThrough)
    }

    func testPicturesAreReadAtTheSizeShown() throws {
        func png(_ w: Int, _ h: Int) throws -> Data {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
            let data = NSMutableData()
            let to = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(to, c.makeImage()!, nil)
            XCTAssertTrue(CGImageDestinationFinalize(to))
            return data as Data
        }
        // A phone's poster: 117 x 175.5 points at 3x.
        let card = ArtCache.Space(CGSize(width: 117, height: 175.5), scale: 3)
        XCTAssertEqual(card, ArtCache.Space(CGSize(width: 104, height: 156), scale: 3), "cards of nearly the same size share a copy")

        let poster = try XCTUnwrap(ArtCache.decode(png(2000, 3000), for: card))
        XCTAssertEqual([poster.image.width, poster.image.height], [384, 576])
        XCTAssertTrue(poster.fills(card))
        XCTAssertFalse(poster.fills(.init(CGSize(width: 402, height: 230), scale: 3)), "a page's backdrop needs it larger")

        let wide = try XCTUnwrap(ArtCache.decode(png(1920, 1080), for: card))
        XCTAssertEqual([wide.image.width, wide.image.height], [1024, 576], "covers the card, though its sides are cut off")

        let small = try XCTUnwrap(ArtCache.decode(png(100, 150), for: card))
        XCTAssertEqual(small.image.width, 100, "never enlarged")
        XCTAssertTrue(small.fills(card), "and not fetched again for more")

        let logo = try XCTUnwrap(ArtCache.decode(png(1200, 1200), for: .logo))
        XCTAssertTrue(ArtCache.Logo(logo.image).seeThrough, "clear parts stay clear")
        XCTAssertNil(ArtCache.decode(Data("not a picture".utf8), for: card))
    }
}
