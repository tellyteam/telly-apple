import SwiftUI

enum Theme {
    static let accent = Color(red: 0x4F / 255, green: 0xC3 / 255, blue: 0xF7 / 255)
    /** Text on the accent: white on this blue is only 2:1, this dark ink is 8:1 (as on the TVs). */
    static let accentInk = Color(red: 0x06 / 255, green: 0x23 / 255, blue: 0x30 / 255)
    /** The same slate as the TV apps (telly-android's Theme.kt, telly-lg's app.css). */
    static let background = Color(red: 0x15 / 255, green: 0x1A / 255, blue: 0x22 / 255)
    static let surface = Color.white.opacity(0.06)
    static let muted = Color(red: 0x98 / 255, green: 0xA4 / 255, blue: 0xB4 / 255)
    /** 4.5:1 or more on the background and on cards, as small text needs; the TV apps' value. */
    static let faint = Color(red: 0x8A / 255, green: 0x96 / 255, blue: 0xA8 / 255)
    /** Behind a channel's logo drawn in dark ink, which the slate would swallow. */
    static let logoLight = Color(white: 0.88)
    static let cardRadius: CGFloat = 12
}

extension View {
    /** A page's main action: a filled accent button with dark ink, never white on the light blue. */
    func primaryButton() -> some View { buttonStyle(.borderedProminent).foregroundStyle(Theme.accentInk) }
}

/** Artwork from the provider, respecting its "allow plain HTTP" setting. Falls back to a titled tile. */
struct Artwork: View {
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    let url: String?
    let title: String
    var contentMode: ContentMode = .fill
    /** Shown when [url] gives no picture (missing, empty or broken). */
    var fallback: String? = nil
    /**
     * A new [url] is a better picture of the same thing (a page's backdrop, after its poster): the
     * old one stays until it's here. Otherwise the tile shows, never another title's picture.
     */
    var improves = false
    @State private var image: CGImage?
    /** The addresses [image] came from. */
    @State private var source: [URL] = []

    private struct Request: Equatable { let urls: [URL]; let space: ArtCache.Space }

    var body: some View {
        let urls = [url, fallback].compactMap { Artwork.allowed($0, app) }
        // Exactly the space it's given: a filled image would otherwise spill outside its frame.
        GeometryReader { g in
            // One already in memory is there from the first frame, with no tile and no fade.
            let ready = urls.first.flatMap(ArtCache.ready)
            let shown = ready ?? (improves || source == urls ? image : nil)
            Color.clear.overlay {
                // The titled tile only until the image arrives, never behind it.
                if let shown {
                    Image(decorative: shown, scale: 1).resizable().aspectRatio(contentMode: contentMode)
                        .transition(.opacity).id(ready == nil ? source : urls)
                } else { placeholder }
            }
            .clipped()
            .task(id: Request(urls: urls, space: .init(g.size, scale: scale))) {
                // Not laid out yet.
                guard g.size.width > 0, g.size.height > 0 else { return }
                let had = ready != nil || (source == urls && image != nil)
                // Kept from the start, so a better one that comes straight away has it to follow.
                if let ready { image = ready; source = urls }
                var loaded: CGImage?
                for candidate in urls where loaded == nil {
                    loaded = await ArtCache.image(candidate, providerId: app.activeId, for: .init(g.size, scale: scale))
                }
                guard !Task.isCancelled, loaded != nil || !improves else { return }
                // Only a picture that wasn't there fades in, not a sharper copy of one that was.
                withAnimation(had ? nil : .easeOut(duration: 0.2)) { image = loaded; source = urls }
            }
        }
    }

    /** The address, if the provider's plain-HTTP setting allows it. */
    static func allowed(_ url: String?, _ app: AppModel) -> URL? {
        url.flatMap(URL.init(string:)).flatMap { u -> URL? in
            guard u.scheme == "https" || (u.scheme == "http" && app.provider?.allowCleartext == true) else { return nil }
            return u
        }
    }

    var placeholder: some View {
        let hue = Double(title.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.45), Color(hue: hue, saturation: 0.4, brightness: 0.16)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .bottomLeading) {
                Text(title).font(.subheadline.weight(.heavy)).foregroundStyle(.white.opacity(0.85)).lineLimit(3).padding(10)
            }
    }
}

/**
 * A channel's picture, filling the space it's given. Providers send either a logo, shown whole on
 * a dark tile (a light one if the logo itself is dark), or a wide picture (a banner for the
 * channel), which fills the tile instead of sitting small inside it.
 */
struct ChannelLogo: View {
    @Environment(AppModel.self) private var app
    let url: String?
    let title: String
    /** The space around a logo. */
    let inset: CGFloat
    @State private var logo: ArtCache.Logo?

    var body: some View {
        let allowed = Artwork.allowed(url, app)
        let shown = allowed.flatMap(ArtCache.readyLogo) ?? logo
        ZStack {
            if let logo = shown {
                let wide = Double(logo.image.width) / Double(max(logo.image.height, 1)) >= 1.45 && !logo.seeThrough
                logo.dark ? Theme.logoLight : Theme.surface
                Color.clear.overlay {
                    Image(decorative: logo.image, scale: 1).resizable().aspectRatio(contentMode: wide ? .fill : .fit)
                }
                .padding(wide ? 0 : inset)
            } else {
                Artwork(url: nil, title: title).placeholder
            }
        }
        .clipped()
        .task(id: url) {
            guard let allowed else { logo = nil; return }
            if shown == nil {
                let loaded = await ArtCache.logo(allowed, providerId: app.activeId)
                withAnimation(.easeOut(duration: 0.2)) { logo = loaded }
            } else { logo = shown }
        }
    }
}

struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                Capsule().fill(Theme.accent).frame(width: g.size.width * fraction)
            }
        }
        .frame(height: 4)
    }
}

/** Card sizes for the width a page has: smaller on a phone (see HomeView), exact in a grid. */
private struct CardScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
private struct PosterWidthKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
extension EnvironmentValues {
    var cardScale: CGFloat {
        get { self[CardScaleKey.self] }
        set { self[CardScaleKey.self] = newValue }
    }
    /** Set by a grid so each poster fills its column. */
    var posterWidth: CGFloat? {
        get { self[PosterWidthKey.self] }
        set { self[PosterWidthKey.self] = newValue }
    }
}

/** A 2:3 poster for films and series. */
struct PosterCard: View {
    @Environment(\.cardScale) private var scale
    @Environment(\.posterWidth) private var gridWidth
    /** What it opens, which grows out of its picture. */
    var link: AnyHashable? = nil
    let title: String
    let image: String?
    var progress: Double?
    var fixedWidth: CGFloat?
    /** Watched (PLAYBACK.md, Watched titles): labelled ✓ Watched, with no progress bar. */
    var watched = false
    /** In My List, a watched poster is dimmed a little; the label and title stay at full strength. */
    var dimmed = false

    private var width: CGFloat { fixedWidth ?? gridWidth ?? 150 * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: image, title: title)
                .frame(width: width, height: width * 1.5)
                .opacity(watched && dimmed ? 0.5 : 1)
                .overlay(alignment: .bottom) {
                    if let progress, !watched { ProgressBar(fraction: progress).padding(8) }
                }
                .overlay(alignment: .topLeading) { if watched { WatchedBadge().padding(8) } }
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
                .zoomSource(link)
            Text(title).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).frame(width: width, alignment: .leading)
        }
        // VoiceOver reads a card as one thing: its name, and how much is watched.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(watched ? "Watched" : progress.map { "\(Int(($0 * 100).rounded())) percent watched" } ?? "")
    }
}

/** "✓ Watched", on a poster or beside a page's title. */
struct WatchedBadge: View {
    var body: some View {
        Label("Watched", systemImage: "checkmark").labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
    }
}

/** A 16:9 card with a caption, for Continue watching. */
struct LandscapeCard: View {
    @Environment(\.cardScale) private var scale
    let title: String
    let subtitle: String
    let image: String?
    /** Shown when [image] gives no picture. */
    var fallback: String?
    /** [image] is a channel's logo, shown whole, rather than a picture to fill the card. */
    var logo = false
    var badge: String?
    var progress: Double?

    private var width: CGFloat { 300 * scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if logo { ChannelLogo(url: image, title: title, inset: 24) } else { Artwork(url: image, title: title, fallback: fallback) }
            }
                .frame(width: width, height: width * 9 / 16)
                .overlay(alignment: .topLeading) {
                    if let badge {
                        Text(badge).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5)).padding(8)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let progress { ProgressBar(fraction: progress).padding(10) }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(subtitle).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, subtitle, badge].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(progress.map { "\(Int(($0 * 100).rounded())) percent watched" } ?? "")
    }
}

/** A titled, horizontally scrolling row. */
struct Shelf<Content: View>: View {
    @Environment(\.compactWidth) private var compact
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold)).padding(.horizontal, pageInset(compact))
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: compact ? 12 : 16) { content }.padding(.horizontal, pageInset(compact))
            }
        }
    }
}

/** My List on a film's or series' page: the plus turns into a tick. */
struct MyListButton: View {
    @Environment(AppModel.self) private var app
    let kind: FavKind
    let id: String

    var body: some View {
        let on = app.isFavourite(kind, id)
        Button { app.toggleFavourite(kind, id); lightTap() } label: {
            Label { Text(on ? "In My List" : "My List") } icon: { Image(systemName: on ? "checkmark" : "plus").contentTransition(.symbolEffect(.replace)) }
        }
        .buttonStyle(.bordered)
        .animation(.easeOut(duration: 0.2), value: on)
    }
}

/** For a heart or star toggle in context menus. */
struct FavouriteMenuItem: View {
    @Environment(AppModel.self) private var app
    let kind: FavKind
    let id: String

    var body: some View {
        let on = app.isFavourite(kind, id)
        Button { app.toggleFavourite(kind, id); lightTap() } label: {
            Label(on ? "Remove from My List" : "Add to My List", systemImage: on ? "heart.slash" : "heart")
        }
    }
}

/** The telly wordmark: one drawing shared by every app and icon (telly-brand). */
struct Wordmark: View {
    var height: CGFloat = 28
    var body: some View {
        Image("Wordmark").resizable().renderingMode(.template).aspectRatio(contentMode: .fit)
            .frame(height: height).foregroundStyle(.white).accessibilityLabel("telly")
    }
}
