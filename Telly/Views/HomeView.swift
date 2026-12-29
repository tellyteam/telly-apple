import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    /** On iPhone: Refresh and Downloads at the top right, with no bar for them. */
    var shortcuts = false
    /** A Continue watching entry's own page, opened from it (its menu, or the banner's button). */
    @State private var openSeries: Series?
    @State private var openFilm: FilmLink?

    var body: some View {
        let watching = app.continueWatching, hero = watching.first
        // On a phone-sized screen the row starts after the one in the big picture, not with it again.
        let row = shortcuts && compact ? Array(watching.dropFirst()) : watching
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let hero { Hero(entry: hero, open: open) } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Welcome to telly").font(.largeTitle.weight(.bold))
                        Text(app.provider?.isXtream == true
                             ? "Pick something from Live TV, Series or Films, and it'll show up here next time."
                             : "Pick something from Live TV, and it'll show up here next time.").foregroundStyle(Theme.muted)
                    }
                    // Below Refresh and Downloads, when they're over the top.
                    .padding(.horizontal, pageInset(compact)).padding(.top, shortcuts ? 60 : 20)
                }
                if Plus.shared.reminderDue {
                    PlusReminder().padding(.horizontal, pageInset(compact))
                }
                if !row.isEmpty {
                    Shelf(title: "Continue watching") {
                        ForEach(row, id: \.slot) { h in ContinueCard(entry: h, open: open) }
                    }
                }
                let mine = app.favouriteItems()
                // Films and series in one row, channels in their own: each row's cards are one shape.
                if !(mine.films.isEmpty && mine.series.isEmpty) {
                    Shelf(title: "My List") {
                        ForEach(mine.series) { s in
                            NavigationLink(value: SeriesLink(series: s, row: "mylist")) { PosterCard(link: SeriesLink(series: s, row: "mylist"), title: s.name, image: s.cover, watched: app.isWatched(.series, s.id), dimmed: true) }.buttonStyle(.plain)
                        }
                        ForEach(mine.films) { f in
                            NavigationLink(value: FilmLink(film: f, row: "mylist")) { PosterCard(link: FilmLink(film: f, row: "mylist"), title: f.name, image: f.logo, watched: app.isWatched(.film, f.id), dimmed: true) }.buttonStyle(.plain)
                        }
                    }
                }
                if !mine.live.isEmpty {
                    Shelf(title: "Favourite channels") {
                        ForEach(mine.live) { c in
                            Button { app.playChannel(c) } label: { ChannelTile(channel: c) }.buttonStyle(.plain)
                        }
                    }
                }
                let films = app.recentlyAdded()
                if !films.isEmpty {
                    Shelf(title: "Recently added films") {
                        ForEach(films) { f in
                            NavigationLink(value: FilmLink(film: f, row: "new")) {
                                PosterCard(link: FilmLink(film: f, row: "new"), title: f.name, image: f.logo, progress: app.progressOf(f.url).map(\.fraction), watched: app.isWatched(.film, f.id))
                            }
                            .buttonStyle(.plain)
                            .contextMenu { FavouriteMenuItem(kind: .film, id: f.id) }
                        }
                    }
                }
                let series = app.recentlyUpdatedSeries()
                if !series.isEmpty {
                    Shelf(title: "Recently updated series") {
                        ForEach(series) { s in
                            NavigationLink(value: SeriesLink(series: s, row: "new")) { PosterCard(link: SeriesLink(series: s, row: "new"), title: s.name, image: s.cover, watched: app.isWatched(.series, s.id)) }
                                .buttonStyle(.plain)
                                .contextMenu { FavouriteMenuItem(kind: .series, id: s.id) }
                        }
                    }
                }
                if let error = app.loadError { Text(error).foregroundStyle(.orange).padding(.horizontal, pageInset(compact)) }
            }
            .padding(.bottom, 40)
            // Smaller cards on a phone, so a row shows more than two.
            .environment(\.cardScale, compact ? 0.78 : 1)
        }
        .refreshable { await app.refresh() }
        .navigationTitle("")
        .inlineTitle()
        // Only the billboard's artwork runs up under the status bar; without one, Home starts below it.
        .ignoresSafeArea(edges: hero == nil ? [] : .top)
        // Over the page, not in what scrolls: they stay at the top as Home scrolls under them.
        // After the billboard's reach under the status bar, so they stay below it.
        .overlay(alignment: .topTrailing) {
            if shortcuts {
                HStack(spacing: 10) {
                    RefreshIcon()
                    if app.downloadsShown { DownloadsIcon() }
                }
                .glassGroup()
                .padding(.top, 10)
                .padding(.trailing, pageInset(compact))
            }
        }
        .background(Theme.background.ignoresSafeArea())
        // A see-through bar rather than none, so the sidebar button stays.
        .clearBar()
        .detailDestinations()
        .navigationDestination(item: $openSeries) { SeriesDetailView(series: $0) }
        .navigationDestination(item: $openFilm) { FilmDetailView(film: $0.film) }
    }

    /** Opens [entry]'s series or film page: its episodes to download, say. Not for live TV. */
    private func open(_ entry: LastWatched) {
        if entry.isFilm { openFilm = FilmLink(film: app.film(entry.current.id) ?? entry.current) }
        else if let s = entry.seriesId.flatMap(app.seriesItem) { openSeries = s }
    }
}

extension LastWatched {
    /** What its page is called, if it has one: a series' episodes, a film's details. */
    var pageLabel: String? { live ? nil : isFilm ? "Details" : seriesId == nil ? nil : "Episodes" }
}

/** The big "pick up where you left off" banner. */
private struct Hero: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    let entry: LastWatched
    let open: (LastWatched) -> Void

    var body: some View {
        let item = entry.current
        let p = entry.live ? nil : app.progressOf(item.url)
        ZStack(alignment: .bottomLeading) {
            // Runs up under the status bar, so the top of the screen matches the rest of Home.
            ZStack {
                if !entry.live, let art = entry.art ?? item.logo { Artwork(url: art, title: "") }
            }
                .frame(maxWidth: .infinity).frame(height: compact ? 420 : 340)
                .clipped()
                .background(LinearGradient(colors: [Theme.accent.opacity(0.18), Theme.background], startPoint: .topTrailing, endPoint: .bottomLeading))
                .overlay(LinearGradient(colors: [.clear, Theme.background.opacity(compact ? 0.85 : 0.5), Theme.background],
                                        startPoint: compact ? UnitPoint(x: 0.5, y: 0.25) : .top, endPoint: .bottom))
                // Beside the picture on a wide page; under it on a phone, where the fade below is enough.
                .overlay { if !compact { LinearGradient(colors: [Theme.background.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing) } }
                // A channel's logo, whole and above the fade: filling the banner it would be a blur of one corner.
                .overlay(alignment: compact ? .center : .trailing) {
                    if entry.live, let logo = item.logo {
                        ChannelLogo(url: logo, title: "", inset: 18).frame(width: 200, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
                            .padding(.trailing, compact ? 0 : 60).padding(.bottom, compact ? 60 : 0)
                    }
                }
            VStack(alignment: .leading, spacing: 8) {
                Text("PICK UP WHERE YOU LEFT OFF").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                Text(entry.isFilm || entry.live ? item.name : entry.heading).font((compact ? Font.title : .largeTitle).weight(.bold)).lineLimit(2)
                Text(subtitle(entry)).foregroundStyle(Theme.muted)
                if let p { ProgressBar(fraction: p.fraction).frame(width: 240) }
                HStack(spacing: 10) {
                    Button { app.resume(entry) } label: { Label(p.map { Playback.resumePosition($0) > 0 } == true ? "Resume" : "Play", systemImage: "play.fill") }
                        .primaryButton()
                    // The series' page, to download the next episodes; a film's, to download it.
                    if let label = entry.pageLabel { Button(label) { open(entry) }.buttonStyle(.bordered) }
                }
                .padding(.top, 4)
            }
            .padding(pageInset(compact))
        }
        .contentShape(Rectangle())
        .contextMenu { ContinueMenu(entry: entry, open: open) }
    }
}

/** What a Continue watching entry offers when held: its page, and leaving the row. */
private struct ContinueMenu: View {
    @Environment(AppModel.self) private var app
    let entry: LastWatched
    let open: (LastWatched) -> Void

    var body: some View {
        if entry.pageLabel != nil {
            Button { open(entry) } label: { Label(entry.isFilm ? "Go to film" : "Go to series", systemImage: entry.isFilm ? "film" : "list.bullet") }
        }
        // The app-wide accent would otherwise colour the icon blue beside the red text.
        Button(role: .destructive) { app.removeFromHistory(entry) } label: { Label("Remove from Continue watching", systemImage: "xmark.circle") }
            .tint(.red)
    }
}

/** Fetches the lists again (PLAYBACK.md, Lists), over the top of Home on iPhone; spins while it does. */
private struct RefreshIcon: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { Task { await app.refresh() } } label: {
            ZStack {
                if app.refreshing { ProgressView() } else {
                    Image(systemName: "arrow.clockwise").font(.system(size: 20, weight: .semibold)).symbolVariant(.fill)
                }
            }
            .foregroundStyle(.primary)
            .tabBarDisc()
        }
        .buttonStyle(.plain)
        .disabled(app.refreshing)
        .accessibilityLabel(app.refreshing ? "Updating your lists" : "Refresh lists")
    }
}

/** Refresh in a page's bar (Browse and Library on iPhone), drawn as iOS draws the bar's other buttons. */
struct RefreshButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { Task { await app.refresh() } } label: {
            if app.refreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
        }
        .disabled(app.refreshing)
        .accessibilityLabel(app.refreshing ? "Updating your lists" : "Refresh lists")
    }
}

extension View {
    /** Refresh at the left of the page's bar, where Browse and Library have room for it. */
    func refreshInBar() -> some View {
        toolbar { ToolbarItem(placement: .navigation) { RefreshButton() } }
    }
}

/** Downloads, beside Refresh over the top of Home on iPhone: a way to Library's Downloads, not a page of its own. */
private struct DownloadsIcon: View {
    @Environment(\.showDownloads) private var showDownloads

    var body: some View {
        Button { showDownloads?() } label: {
            Image(systemName: Page.downloads.icon)
                .font(.system(size: 20, weight: .semibold)).symbolVariant(.fill)
                .foregroundStyle(.primary)
                .tabBarDisc()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Downloads")
    }
}

extension View {
    /** Buttons made with tabBarDisc side by side: drawn together, which is less work, and kept apart. */
    @ViewBuilder fileprivate func glassGroup() -> some View {
        #if os(iOS)
        if #available(iOS 26, *) { GlassEffectContainer(spacing: 0) { self } } else { self }
        #else
        self
        #endif
    }

    /** Made like the tab bar below it: Liquid Glass on iOS 26, the bar's frosted material before. */
    @ViewBuilder fileprivate func tabBarDisc() -> some View {
        let sized = frame(width: 44, height: 44).contentShape(Circle())
        #if os(iOS)
        if #available(iOS 26, *) {
            sized.glassEffect(.regular.interactive(), in: .circle)
        } else {
            sized.background(.bar, in: Circle())
        }
        #else
        sized.background(.bar, in: Circle())
        #endif
    }
}

func subtitle(_ h: LastWatched) -> String {
    if h.live { return "Live TV · \(h.current.group)" }
    if h.isFilm { return "Film" }
    return "\(h.current.group) · \(h.current.name)"
}

private struct ContinueCard: View {
    @Environment(AppModel.self) private var app
    let entry: LastWatched
    let open: (LastWatched) -> Void

    var body: some View {
        let item = entry.items[entry.continueIndex(app.progressOf)]
        Button { app.resume(entry) } label: {
            LandscapeCard(title: entry.isFilm || entry.live ? item.name : entry.heading,
                          subtitle: entry.isFilm ? "Film" : entry.live ? item.group : "\(item.group) · \(item.name)",
                          image: entry.live ? item.logo : (entry.isFilm ? item.logo : item.logo ?? entry.art),
                          fallback: entry.live || entry.isFilm ? nil : entry.art,
                          logo: entry.live,
                          badge: entry.live ? "Live" : entry.isFilm ? "Film" : entry.newEpisodes == true ? "New episodes" : nil,
                          progress: entry.live ? nil : app.progressOf(item.url).map(\.fraction))
        }
        .buttonStyle(.plain)
        .contextMenu { ContinueMenu(entry: entry, open: open) }
    }
}

/** A live channel in a row. */
struct ChannelTile: View {
    @Environment(\.cardScale) private var scale
    let channel: Channel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChannelLogo(url: channel.logo, title: channel.name, inset: 18)
                .frame(width: 200 * scale, height: 112 * scale)
                .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
            Text(channel.name).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).frame(width: 200 * scale, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(channel.name)
    }
}

/**
 * Films and series travel as their own navigation values, with the row they were opened from: the
 * page grows out of that row's poster, though the same title can be in another row too.
 */
struct FilmLink: Hashable { let film: Channel; var row = "" }
struct SeriesLink: Hashable { let series: Series; var row = "" }

extension EnvironmentValues {
    /** Joins a poster to the page it opens. */
    @Entry var posterZoom: Namespace.ID? = nil
}

private struct DetailDestinations: ViewModifier {
    @Namespace private var zoom

    func body(content: Content) -> some View {
        content.environment(\.posterZoom, zoom)
            .navigationDestination(for: SeriesLink.self) { SeriesDetailView(series: $0.series).zoomed(from: $0, in: zoom) }
            .navigationDestination(for: FilmLink.self) { FilmDetailView(film: $0.film).zoomed(from: $0, in: zoom) }
    }
}

private struct ZoomSource: ViewModifier {
    @Environment(\.posterZoom) private var zoom
    let link: AnyHashable?

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27, *), let zoom, let link {
            content.matchedTransitionSource(id: link, in: zoom) { $0.clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius)) }
        } else { content }
        #else
        content
        #endif
    }
}

extension View {
    /** Film and series pages, reachable from any page. */
    func detailDestinations() -> some View { modifier(DetailDestinations()) }

    /** The poster [link]'s page grows out of. */
    func zoomSource(_ link: AnyHashable?) -> some View { modifier(ZoomSource(link: link)) }

    /**
     * A page that grows out of its poster. iOS 27 and later: on iOS 26 a poster can vanish after a
     * swipe back, so earlier versions keep the usual slide.
     */
    @ViewBuilder fileprivate func zoomed(from link: AnyHashable, in zoom: Namespace.ID) -> some View {
        #if os(iOS)
        if #available(iOS 27, *) { navigationTransition(.zoom(sourceID: link, in: zoom)) } else { self }
        #else
        self
        #endif
    }
}
