import CryptoKit
import Foundation
import ImageIO
import SwiftUI

/**
 * Artwork kept on the device for what's downloaded, in My List or in Continue watching, so those
 * cards keep their pictures with no connection. Everything else comes from the network as it's
 * shown. One folder per provider, files named by a hash of the address; a provider's folder only
 * ever holds what it currently needs.
 */
enum ArtCache {
    private static var dir: URL { Device.dataDirectory.appendingPathComponent("art", isDirectory: true) }

    private static func file(_ url: URL, _ providerId: String) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(providerId, isDirectory: true).appendingPathComponent(name)
    }

    /**
     * The space a picture has to fill, in pixels, rounded up so that cards of nearly the same size
     * share one copy.
     */
    struct Space: Hashable, Sendable {
        let width: Int, height: Int

        init(_ size: CGSize, scale: CGFloat) {
            func up(_ points: CGFloat) -> Int { max(1, Int((points * scale / 192).rounded(.up))) * 192 }
            (width, height) = (up(size.width), up(size.height))
        }

        /** Channel logos: one size for every place they're shown. */
        static let logo = Space(CGSize(width: 576, height: 384), scale: 1)
    }

    /** A decoded picture, no larger than it was needed. */
    final class Picture: @unchecked Sendable {
        let image: CGImage
        /** As large as the provider sent it: there's no more detail to be had. */
        let whole: Bool

        init(_ image: CGImage, whole: Bool) { self.image = image; self.whole = whole }

        /** Sharp in [space]. */
        func fills(_ space: Space) -> Bool { whole || (image.width >= space.width - 1 && image.height >= space.height - 1) }
    }

    /**
     * Decoded pictures, so scrolling back past a card shows it at once: one for each address, at
     * the largest size asked for so far.
     */
    private static let memory: NSCache<NSURL, Picture> = {
        let c = NSCache<NSURL, Picture>()
        c.totalCostLimit = 128 << 20
        return c
    }()

    /** Pictures as they came, for when a page shows one larger than its card did. */
    private static let files: NSCache<NSURL, NSData> = {
        let c = NSCache<NSURL, NSData>()
        c.totalCostLimit = 24 << 20
        return c
    }()

    /**
     * Reads a picture at the size it's shown, here and now: left to itself, the system reads the
     * whole thing on the main thread as it's first drawn, in the middle of a scroll.
     */
    static func decode(_ data: Data, for space: Space) -> Picture? {
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = (facts[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (facts[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 {
            // A photo can be stored on its side.
            let turned = ((facts[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) > 4
            // Filling the space, so its shorter side is what has to be long enough. Never enlarged.
            let shrink = min(1, max(Double(space.width) / (turned ? h : w), Double(space.height) / (turned ? w : h)))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int((max(w, h) * shrink).rounded(.up)),
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return Picture(image, whole: shrink == 1) }
            if let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return Picture(image, whole: true) }
        }
        // What ImageIO can't read (an SVG, say), the system's own image type sometimes can.
        #if os(iOS)
        let image = UIImage(data: data)?.cgImage
        #else
        let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
        return image.map { Picture($0, whole: true) }
    }

    /** What's in memory for [url], if anything: perhaps smaller than it's about to be shown. */
    static func ready(_ url: URL) -> CGImage? { memory.object(forKey: url as NSURL)?.image }

    /**
     * The saved copy if there is one, otherwise from the network, large enough for [space]. A
     * failed fetch is tried twice more: on a first launch the logos race the whole catalogue's
     * download, and a card that gave up kept its placeholder until its page was opened again.
     */
    static func image(_ url: URL, providerId: String?, for space: Space) async -> CGImage? {
        let key = url as NSURL
        let held = memory.object(forKey: key)
        if let held, held.fills(space) { return held.image }
        let saved = providerId.map { file(url, $0) }
        let picture = await Task.detached(priority: .userInitiated) { () -> Picture? in
            if let data = files.object(forKey: key), let picture = decode(data as Data, for: space) { return picture }
            if let saved, let data = try? Data(contentsOf: saved), let picture = decode(data, for: space) { return picture }
            for wait in [0, 2, 5] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard let (data, response) = try? await URLSession.shared.data(from: url) else { continue }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if status == 200 {
                    guard let picture = decode(data, for: space) else { return nil }
                    // Nothing larger will be wanted of one that's whole already.
                    if !picture.whole { files.setObject(data as NSData, forKey: key, cost: data.count) }
                    return picture
                }
                // Missing or refused won't change on a retry; a busy server might.
                if status < 500 && status != 429 { return nil }
            }
            return nil
        }.value
        // Couldn't be had larger: the smaller one still beats a placeholder.
        guard let picture else { return held?.image }
        // Two sizes can be on their way at once: the larger is the one to keep.
        if let now = memory.object(forKey: key), now.image.width > picture.image.width { return now.image }
        memory.setObject(picture, forKey: key, cost: picture.image.bytesPerRow * picture.image.height)
        return picture.image
    }

    /** A channel's picture, and what it needs behind it. */
    struct Logo: @unchecked Sendable {
        let image: CGImage
        /** Partly clear: a logo cut out to sit on something, not a picture. */
        let seeThrough: Bool
        /** See-through and mostly dark ink: only readable on something light. */
        let dark: Bool

        init(_ image: CGImage) {
            self.image = image
            let side = 32
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            guard drawn else { (seeThrough, dark) = (false, false); return }
            var clear = 0, inked = 0, darkInk = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Double(pixels[i + 3])
                if alpha < 32 { clear += 1; continue }
                // Edges are part clear: what they'd be at full strength.
                let light = (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) / alpha
                if alpha > 128 { inked += 1; if light < 0.25 { darkInk += 1 } }
            }
            seeThrough = clear * 10 > side * side
            dark = seeThrough && inked > 0 && darkInk * 2 > inked
        }
    }

    private final class LogoBox { let logo: Logo; init(_ logo: Logo) { self.logo = logo } }
    private static let logos: NSCache<NSURL, LogoBox> = {
        let c = NSCache<NSURL, LogoBox>()
        c.countLimit = 300
        return c
    }()

    /** The logo at [url], if it's in memory. */
    static func readyLogo(_ url: URL) -> Logo? { logos.object(forKey: url as NSURL)?.logo }

    /** [image], with what it needs behind it worked out once, off the main thread. */
    static func logo(_ url: URL, providerId: String?) async -> Logo? {
        if let hit = logos.object(forKey: url as NSURL) { return hit.logo }
        guard let image = await image(url, providerId: providerId, for: .logo) else { return nil }
        let logo = await Task.detached(priority: .userInitiated) { Logo(image) }.value
        logos.setObject(LogoBox(logo), forKey: url as NSURL)
        return logo
    }

    /**
     * Makes a provider's saved artwork exactly [urls]: fetches what's missing, deletes the rest,
     * and drops the folders of providers that are gone. Stops quietly if cancelled.
     */
    static func keep(_ urls: Set<URL>, providerId: String, providers: Set<String>) async {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where !providers.contains(old.lastPathComponent) {
                try? fm.removeItem(at: old)
            }
            let folder = dir.appendingPathComponent(providerId, isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let wanted = Dictionary(urls.map { (file($0, providerId).lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where wanted[old.lastPathComponent] == nil {
                try? fm.removeItem(at: old)
            }
            for (name, url) in wanted where !fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
                if Task.isCancelled { return }
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, decode(data, for: .logo) != nil else { continue }
                try? data.write(to: folder.appendingPathComponent(name), options: [.atomic, Device.fileProtection])
            }
        }.value
    }
}

/** Keeps the active provider's saved artwork in step with its downloads, My List and Continue watching. */
struct ArtKeeper: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        // Nothing until the lists have loaded: My List would look empty and lose its artwork.
        Color.clear.task(id: app.live == nil ? nil : wanted) {
            guard let id = app.activeId, app.live != nil else { return }
            // Settles first: My List and progress change in bursts.
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await ArtCache.keep(wanted, providerId: id, providers: Set(app.providers.map(\.id)))
        }
    }

    private var wanted: Set<URL> {
        let mine = app.favouriteItems()
        var art: [String?] = mine.live.map(\.logo) + mine.films.map(\.logo) + mine.series.map(\.cover)
        for h in app.continueWatching {
            let item = h.items[h.continueIndex(app.progressOf)]
            art += [h.art, item.logo]
        }
        art += Downloads.shared.items(for: app.activeId).map(\.art)
        return Set(art.compactMap { Artwork.allowed($0, app) })
    }
}
