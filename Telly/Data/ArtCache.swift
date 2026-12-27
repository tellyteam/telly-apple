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

    /** Decoded images, so scrolling back past a card doesn't decode it again. */
    private static let memory: NSCache<NSURL, CGImage> = {
        let c = NSCache<NSURL, CGImage>()
        c.countLimit = 300
        return c
    }()

    private static func decode(_ data: Data) -> CGImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        // What ImageIO can't read (an SVG, say), the system's own image type sometimes can.
        #if os(iOS)
        return UIImage(data: data)?.cgImage
        #else
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    /**
     * The saved copy if there is one, otherwise from the network. A failed fetch is tried twice
     * more: on a first launch the logos race the whole catalogue's download, and a card that gave
     * up kept its placeholder until its page was opened again.
     */
    static func image(_ url: URL, providerId: String?) async -> CGImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        let saved = providerId.map { file(url, $0) }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            if let saved, let data = try? Data(contentsOf: saved), let image = decode(data) { return image }
            for wait in [0, 2, 5] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard let (data, response) = try? await URLSession.shared.data(from: url) else { continue }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if status == 200 { return decode(data) }
                // Missing or refused won't change on a retry; a busy server might.
                if status < 500 && status != 429 { return nil }
            }
            return nil
        }.value
        if let image { memory.setObject(image, forKey: url as NSURL) }
        return image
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

    /** [image], with what it needs behind it worked out once, off the main thread. */
    static func logo(_ url: URL, providerId: String?) async -> Logo? {
        if let hit = logos.object(forKey: url as NSURL) { return hit.logo }
        guard let image = await image(url, providerId: providerId) else { return nil }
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
                      (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, decode(data) != nil else { continue }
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
