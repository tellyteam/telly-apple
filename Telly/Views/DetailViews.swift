import SwiftUI

struct FilmDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    let film: Channel
    @State private var details: Details?

    var body: some View {
        let p = app.progressOf(film.url)
        let resumable = Playback.resumePosition(p) > 0
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Artwork(url: details?.backdrop ?? film.logo, title: "", improves: true)
                    .frame(height: compact ? 230 : 320)
                    .clipped()
                    .overlay(LinearGradient(colors: [.clear, Theme.background], startPoint: .center, endPoint: .bottom))
                    // Keeps the status bar and back button readable over bright artwork.
                    .overlay(LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4)))
                HStack(alignment: .top, spacing: 28) {
                    // The poster beside the details when there's room; on a phone the backdrop is enough.
                    if !compact { PosterCard(title: "", image: film.logo, fixedWidth: 180).offset(y: -90).padding(.bottom, -90).accessibilityHidden(true) }
                    VStack(alignment: .leading, spacing: 12) {
                        Text(film.name).font((compact ? Font.title : .largeTitle).weight(.bold)).accessibilityAddTraits(.isHeader)
                        HStack(spacing: 10) {
                            if app.isWatched(.film, film.id) { WatchedBadge() }
                            Text(facts(details, group: film.group)).foregroundStyle(Theme.muted)
                        }
                        if let p, resumable {
                            HStack { ProgressBar(fraction: p.fraction).frame(width: 200); Text("\(p.minutesLeft) min left").font(.caption).foregroundStyle(Theme.muted) }
                        }
                        ActionButtons {
                            Button { app.playFilm(film) } label: { Label(resumable ? "Resume" : "Play", systemImage: "play.fill") }.primaryButton()
                        } rest: {
                            if resumable { Button("Play from the start") { app.playFilm(film, fromStart: true) }.buttonStyle(.bordered) }
                            let fav = app.isFavourite(.film, film.id)
                            Button { app.toggleFavourite(.film, film.id) } label: { Label(fav ? "In My List" : "My List", systemImage: fav ? "checkmark" : "plus") }
                                .buttonStyle(.bordered)
                            DownloadButton(item: film, kind: .film).buttonStyle(.bordered)
                        }
                        if let plot = details?.plot { Text(plot).frame(maxWidth: 640, alignment: .leading) }
                        if let cast = details?.cast { Text("Cast: \(cast)").font(.callout).foregroundStyle(Theme.muted).frame(maxWidth: 640, alignment: .leading) }
                    }
                }
                .padding(.horizontal, compact ? 16 : 28)
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .noBarTitle()
        .artworkPage()
        .task(id: film.id) { await load() }
    }

    private func load() async {
        guard let p = app.provider else { return }
        if let cached = try? await Repo.filmDetails(p, film, .cache) { details = cached }
        if let fresh = try? await Repo.filmDetails(p, film, .network) {
            // Fades in when there was nothing here; the same details again just take their place.
            withAnimation(details == nil ? .easeOut(duration: 0.2) : nil) { details = fresh }
        }
    }
}

func facts(_ d: Details?, group: String) -> String {
    [d?.year, d?.runtime, d?.genre ?? group, d?.rating.map { "★ \($0)" }].compactMap { $0 }.joined(separator: " · ")
}

struct SeriesDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    let series: Series
    @State private var data: SeriesData?
    @State private var failed: String?
    @State private var season = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Artwork(url: data?.details.backdrop ?? series.cover, title: "", improves: true)
                    .frame(height: compact ? 230 : 300)
                    .clipped()
                    .overlay(LinearGradient(colors: [.clear, Theme.background], startPoint: .center, endPoint: .bottom))
                    // Keeps the status bar and back button readable over bright artwork.
                    .overlay(LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.4)))
                VStack(alignment: .leading, spacing: 12) {
                    Text(series.name).font((compact ? Font.title : .largeTitle).weight(.bold)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        if app.isWatched(.series, series.id) { WatchedBadge() }
                        Text(facts(data?.details, group: series.group)).foregroundStyle(Theme.muted)
                    }
                    ActionButtons {
                        if let (s, i) = resumeAt {
                            let ep = data!.seasons[s].episodes[i]
                            let started = Playback.resumePosition(app.progressOf(ep.url)) > 0
                            Button { app.playEpisode(series, data!.seasons[s].episodes, i) } label: {
                                Label("\(started ? "Resume" : "Play") \(data!.seasons[s].name.replacingOccurrences(of: "Season ", with: "S")):E\(i + 1)", systemImage: "play.fill")
                            }
                            .primaryButton()
                        }
                    } rest: {
                        let fav = app.isFavourite(.series, series.id)
                        Button { app.toggleFavourite(.series, series.id) } label: { Label(fav ? "In My List" : "My List", systemImage: fav ? "checkmark" : "plus") }
                            .buttonStyle(.bordered)
                    }
                    if let plot = data?.details.plot ?? series.plot { Text(plot).frame(maxWidth: 680, alignment: .leading) }
                }
                .padding(.horizontal, compact ? 16 : 28)
                if let data {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { seasonControls(data) }
                        VStack(alignment: .leading, spacing: 12) { seasonControls(data) }
                    }
                    .padding(.horizontal, compact ? 16 : 28)
                    if data.seasons.indices.contains(season) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(data.seasons[season].episodes.enumerated()), id: \.element.id) { i, ep in
                                EpisodeRow(episode: ep, series: series) { app.playEpisode(series, data.seasons[season].episodes, i) }
                            }
                        }
                        .padding(.horizontal, compact ? 8 : 20)
                    }
                } else {
                    Text(failed ?? "Loading episodes…").foregroundStyle(Theme.muted).padding(.horizontal, compact ? 16 : 28)
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .noBarTitle()
        .artworkPage()
        .task(id: series.id) { await load() }
    }

    @ViewBuilder private func seasonControls(_ data: SeriesData) -> some View {
        if data.seasons.count > 1 {
            let picker = Picker("Season", selection: $season) {
                ForEach(data.seasons.indices, id: \.self) { Text(data.seasons[$0].name).tag($0) }
            }
            // Segments while they fit; a menu on a phone or for a long-running series.
            if compact || data.seasons.count > 5 { picker.pickerStyle(.menu).fixedSize() } else { picker.pickerStyle(.segmented) }
        }
        if data.seasons.indices.contains(season), let id = app.activeId,
           data.seasons[season].episodes.contains(where: { Downloads.canDownload($0.url) && Downloads.shared.item(id, $0.url) == nil }) {
            let rest = rest(data)
            // Side by side where they fit on one line each, else one under the other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { downloadButtons(rest, data) }
                VStack(alignment: .leading, spacing: 10) { downloadButtons(rest, data) }
            }
        }
    }

    @ViewBuilder private func downloadButtons(_ rest: [Channel], _ data: SeriesData) -> some View {
        // Part-way through this season: from the episode you're on, skipping any finished.
        if !rest.isEmpty {
            Button { download(rest) } label: { Label("Download the rest", systemImage: "arrow.down.circle").lineLimit(1) }
                .primaryButton()
        }
        Button { download(data.seasons[season].episodes) } label: { Label("Download season", systemImage: "arrow.down.circle").lineLimit(1) }
            .buttonStyle(.bordered)
    }

    private func download(_ episodes: [Channel]) {
        guard let id = app.activeId else { return }
        for ep in episodes {
            Downloads.shared.add(providerId: id, ep, kind: .episode, show: series.name, seriesId: series.id, art: series.cover)
        }
    }

    /**
     * The shown season's episodes still to watch, when you're part-way through it: the one you're
     * on and those after it, not finished and not downloaded yet. Empty otherwise.
     */
    private func rest(_ data: SeriesData) -> [Channel] {
        guard let id = app.activeId, app.seriesHistory(series.id) != nil, let (s, i) = resumeAt, s == season, i > 0 else { return [] }
        return data.seasons[s].episodes[i...].filter {
            Downloads.canDownload($0.url) && Downloads.shared.item(id, $0.url) == nil && app.progressOf($0.url)?.finished != true
        }
    }

    /** The episode to resume: from history, else the first. */
    private var resumeAt: (Int, Int)? {
        guard let data, !data.seasons.isEmpty else { return nil }
        if let h = app.seriesHistory(series.id) {
            let target = h.items[h.continueIndex(app.progressOf)].id
            for (s, season) in data.seasons.enumerated() {
                if let i = season.episodes.firstIndex(where: { $0.id == target }) { return (s, i) }
            }
        }
        return (0, 0)
    }

    private func load() async {
        guard let p = app.provider else { return }
        if let cached = try? await Repo.seriesData(p, series, .cache) { apply(cached) }
        do {
            if let fresh = try await Repo.seriesData(p, series, .network) {
                // Fades in when there was nothing here; the same episodes again just take their place.
                withAnimation(data == nil ? .easeOut(duration: 0.2) : nil) { apply(fresh) }
                await app.seriesPageFetched(series, fresh)
            }
        } catch {
            if data == nil { failed = error.localizedDescription }
        }
    }

    private func apply(_ d: SeriesData) {
        let first = data == nil
        data = d
        if first, let (s, _) = resumeAt { season = s }
    }
}

private struct EpisodeRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    let episode: Channel
    let series: Series
    let play: () -> Void

    var body: some View {
        let p = app.progressOf(episode.url)
        Button(action: play) {
            HStack(alignment: .top, spacing: compact ? 12 : 16) {
                // A new episode's still is often missing or empty for a few hours: the series' poster instead.
                Artwork(url: episode.logo, title: "", fallback: series.cover)
                    .frame(width: compact ? 128 : 200, height: compact ? 72 : 112)
                    .overlay(alignment: .bottom) { if let p, !p.finished { ProgressBar(fraction: p.fraction).padding(8) } }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    Text(episode.name).font(compact ? .subheadline.weight(.semibold) : .headline).lineLimit(2)
                    HStack(spacing: 8) {
                        if let r = episode.runtime { Text(r) }
                        if let p, p.finished { Text("✓ Watched").foregroundStyle(Theme.accent) }
                        else if let p, Playback.resumePosition(p) > 0 { Text("\(p.minutesLeft) min left") }
                    }
                    .font(.caption).foregroundStyle(Theme.muted)
                    if let plot = episode.plot { Text(plot).font(compact ? .caption : .callout).foregroundStyle(Theme.muted).lineLimit(compact ? 2 : 3) }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            DownloadButton(item: episode, kind: .episode, show: series.name, seriesId: series.id, art: series.cover, compact: true)
                .buttonStyle(.borderless)
                .padding(4)
        }
    }
}
