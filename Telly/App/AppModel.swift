import Foundation
import Observation

/** What the player is asked to play: a playlist (a live group or a season) and where to start. */
struct PlayRequest: Identifiable, Hashable {
    let id = UUID()
    var heading: String
    var live: Bool
    var items: [Channel]
    var index: Int
    var seriesId: String?
    var art: String?
    /** Start here (ms) instead of the saved position. */
    var startAt: Double?
}

struct Settings: Codable, Equatable {
    var autoNext = true
    /** iPhone and iPad: a video pauses when the device is locked, or telly is left without the small window (AwayRules). */
    var pauseAway = true
}

extension Settings {
    /** A setting added since the file was saved takes its default, and the others keep what was chosen. */
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        autoNext = try saved.decodeIfPresent(Bool.self, forKey: .autoNext) ?? autoNext
        pauseAway = try saved.decodeIfPresent(Bool.self, forKey: .pauseAway) ?? pauseAway
    }
}

struct Meta: Codable, Equatable {
    /** When each saved provider's lists were last fetched, by [SavedProvider.id]. */
    var listsUpdated: [String: Double]?
    /** The saved provider in use ([SavedProvider.id]). */
    var activeProvider: String?

    /** Readable once the device has been unlocked since starting: the overnight wake needs the provider in use. */
    func save() { Store.write("meta", self, protection: Device.fileProtectionAfterFirstUnlock) }
}

/** A provider the user has added. [id] is local: it files the provider's own records on this device. */
struct SavedProvider: Codable, Identifiable, Equatable {
    var id: String
    var provider: Provider
    /** When it was added or last edited here (whole ms). */
    var changedAt: Double?
}

/**
 * A telly code the app's own scanner read, waiting for the person to confirm. Never one the system
 * opened: see [AppModel.open].
 */
enum ScannedCode: Identifiable, Equatable {
    /** A device showing its code to be added: this one fills its box, with the link code and a provider. */
    case addDevice(SyncJoin)
    /** An add code: the device showing it left its household's link code in the box, to join. */
    case joinHousehold(SyncJoin)
    /** An older device's `telly://sync` code, with its household's link code in it. */
    case link(String)

    var id: String {
        switch self {
        case let .addDevice(j): return "add-\(j.id)"
        case let .joinHousehold(j): return "join-\(j.id)"
        case let .link(code): return "link-\(code)"
        }
    }

    /** What the scanner read, or nil if it isn't a telly code. */
    static func parse(_ text: String) -> ScannedCode? {
        if let join = SyncJoin.parse(text) { return join.add ? .joinHousehold(join) : .addDevice(join) }
        if let code = SyncLink.parse(text) { return .link(code) }
        return nil
    }
}

/** Kept in the Keychain: the link code is the household's only secret. */
struct SyncConfig: Codable, Equatable {
    var code: String
    var device: String
    var relay: String
}

enum FavKind: String { case live, film, series }
func favKey(_ kind: FavKind, _ id: String) -> String { "\(kind.rawValue):\(id)" }

/** Whole milliseconds: the sync format, and the other apps, use integers. */
private func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

/** The whole app's state: provider, lists, progress, history, My List and sync. Mirrors the LG app (telly-lg). */
@MainActor
@Observable
final class AppModel {
    /** telly's relay: sync always uses it (a link saved with another one is moved to it). */
    #if DEBUG
    /** In development, a local relay can stand in (`TELLY_RELAY=http://localhost:8787`). */
    nonisolated static let relay = ProcessInfo.processInfo.environment["TELLY_RELAY"] ?? "https://sync.gettelly.app"
    #else
    nonisolated static let relay = "https://sync.gettelly.app"
    #endif
    /** Coming back to telly syncs at most this often. */
    private static let syncGapMs: Double = 60_000

    var ready = false
    /** Every provider added on this device; [provider] is the one in use. */
    var providers: [SavedProvider] = [] {
        didSet {
            LoginMask.set(providers)
            Downloads.shared.cleartextAllowed = Set(providers.filter(\.provider.allowCleartext).map(\.id))
        }
    }
    var provider: Provider?
    /** The [SavedProvider.id] of [provider]. */
    var activeId: String?
    /** The provider's lists, each with what's worked out from it (see [Catalogue]). */
    private(set) var liveCatalogue: Catalogue<Channel>?
    private(set) var filmCatalogue: Catalogue<Channel>?
    private(set) var seriesCatalogue: Catalogue<Series>?
    var live: [ItemGroup<Channel>]? { liveCatalogue?.groups }
    var films: [ItemGroup<Channel>]? { filmCatalogue?.groups }
    var series: [ItemGroup<Series>]? { seriesCatalogue?.groups }
    /** Bumped for each list as it's replaced, so a slower, older update never lands after a newer one. */
    @ObservationIgnored private var catalogueTurn = 0
    var refreshing = false
    @ObservationIgnored private var refreshingFor: Provider?
    /** The saved lists have been read (or tried): until then a missing list may still be on its way. */
    @ObservationIgnored private var savedListsRead = false
    var loadError: String?
    var meta = Meta()

    var favourites: [String] = []
    /** Categories starred for the provider in use, as [favKey] of their names. Kept on this device, not synced. */
    private(set) var starredCategories: [String] = []
    /** The newest films and series in starred categories, for Home; nil while there are none. */
    private(set) var starredFilms: [Channel]?
    private(set) var starredSeries: [Series]?
    var progress: [String: Progress] = [:]
    var history: [LastWatched] = []
    var settings = Settings()

    var player: PlayRequest?
    /** The page the sidebar shows (also chosen from the Mac's menu bar). */
    var page: Page? = .home

    var sync: SyncConfig?
    /** A telly code the in-app scanner read, waiting for the user to confirm. */
    var scannedCode: ScannedCode?
    /**
     * A household's link code that came in (from an add code, say) while this device had no telly
     * Plus and the household didn't either: it joins once telly Plus is on.
     */
    var joinAfterPlus: String?
    /** A TV's code that waits for telly Plus (adding it needs a household), and when it was scanned. */
    var addAfterPlus: (join: SyncJoin, at: Date)?
    /** Set once a purchase or restore has given the household telly Plus: RootView says so. */
    var plusTurnedOn = false
    /**
     * Keeping the link code in iCloud Keychain, so this Apple Account's other iPhones and iPads join
     * by themselves: off until the person agrees (Settings → telly Plus, or the one-time question
     * after joining or making a household).
     */
    private(set) var keepsCodeInICloud = UserDefaults.standard.bool(forKey: AppModel.iCloudKey)
    /** Set once, after joining or making a household, to ask about iCloud Keychain. */
    var askAboutICloud = false
    nonisolated static let iCloudKey = "sync.icloud"
    nonisolated static let iCloudAskedKey = "sync.icloudAsked"
    /** This device stopped syncing: a code in iCloud Keychain doesn't join it again by itself. */
    nonisolated static let iCloudLeftKey = "sync.icloudLeft"
    var syncBusy = false
    var syncedAt: Double?
    var syncError: String?
    private var ledger = SyncLedger()

    @ObservationIgnored private var syncSoonTask: Task<Void, Never>?
    /** The signed telly Plus transaction the relay last accepted for this household. */
    @ObservationIgnored private var plusShown: String?
    /** Showing the relay a purchase again, quietly, after it couldn't be reached. */
    @ObservationIgnored private var plusRetry: Task<Void, Never>?
    /** When the player opened, for telly Plus's offer after the first proper watch. */
    @ObservationIgnored private var playingSince: Date?

    /** Waits until telly's files can be read (see [start]). Tests replace it. */
    @ObservationIgnored var untilUnlocked: () async -> Void = { await Device.untilUnlocked() }
    /** The model once it's started, for the overnight wake ([refreshListsOvernight]). */
    private static weak var started: AppModel?

    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0" }

    // MARK: Start-up

    func start() async {
        // Woken for overnight downloads with the phone locked, nothing telly keeps can be read yet:
        // starting then would mean empty lists, and an empty My List and progress (synced to other
        // devices). Downloads run on their own; everything else waits until the phone is unlocked.
        await untilUnlocked()
        settings = Store.read("settings", as: Settings.self) ?? Settings()
        meta = Store.read("meta", as: Meta.self) ?? Meta()
        sync = Keychain.get("sync").flatMap { try? JSONDecoder().decode(SyncConfig.self, from: Data($0.utf8)) }
            .flatMap { SyncCrypto.normaliseCode($0.code) != nil ? SyncConfig(code: $0.code, device: $0.device, relay: Self.relay) : nil }
        providers = loadProviders()
        guard let active = providers.first(where: { $0.id == meta.activeProvider }) ?? providers.first else {
            #if DEBUG
            await DevHooks.signIn(self)
            DevHooks.scanned(self)
            #endif
            ready = true
            await joinFromICloud()
            return
        }
        await activate(active)
        ready = true
        Self.started = self
        await joinFromICloud()
        #if DEBUG
        DevHooks.scanned(self)
        #endif
    }

    // MARK: Saved providers

    private static func newProviderId() -> String { SyncCrypto.hex(SyncCrypto.randomBytes(6)) }

    /** The saved providers. Before there could be several, the one provider and its records were
     *  kept unscoped: they become the first saved provider's. */
    private func loadProviders() -> [SavedProvider] {
        if let text = Keychain.get("providers"), let list = try? JSONDecoder().decode([SavedProvider].self, from: Data(text.utf8)) {
            // Sharing logins between devices was removed: forget what it kept.
            Store.delete("login-ledger")
            return list
        }
        guard let old = Keychain.get("provider").flatMap({ try? JSONDecoder().decode(Provider.self, from: Data($0.utf8)) }) else { return [] }
        let saved = SavedProvider(id: Self.newProviderId(), provider: old, changedAt: nowMs())
        Records.move(from: nil, to: saved.id)
        saveProviders([saved])
        Keychain.delete("provider")
        meta.activeProvider = saved.id
        meta.save()
        return [saved]
    }

    private func saveProviders(_ list: [SavedProvider]) {
        providers = list
        Keychain.set("providers", String(decoding: (try? JSONEncoder().encode(list)) ?? Data("[]".utf8), as: UTF8.self))
    }

    /** Makes [saved] the provider in use: its records, then its lists (saved ones straight away). */
    private func activate(_ saved: SavedProvider) async {
        let r = Records.load(saved.id)
        (favourites, progress, history, ledger) = (r.favourites, r.progress, r.history, r.ledger)
        starredCategories = Store.read(Records.name("starred-categories", saved.id), as: [String].self) ?? []
        activeId = saved.id
        seedWatched()
        // Any watched while telly was closed (or ended before it could remove them).
        clearWatchedDownloads()
        meta.activeProvider = saved.id
        meta.save()
        clearCatalogues()
        await use(saved.provider)
    }

    /** Switches to another saved provider. Not while something plays. */
    func switchProvider(_ id: String) async {
        guard id != activeId, player == nil, let saved = providers.first(where: { $0.id == id }) else { return }
        page = .home
        await activate(saved)
    }

    /** Lists older than this are fetched again when telly opens; the Refresh button fetches them any time. */
    private static let listsStaleMs: Double = 12 * 3_600_000

    /** When the provider in use's lists were last fetched. */
    var listsUpdatedAt: Double? { activeId.flatMap { meta.listsUpdated?[$0] } }

    /**
     * Shows each saved list as soon as it's read, without holding up Home, then fetches them again
     * if they're old (PLAYBACK.md, Lists).
     */
    private func use(_ p: Provider, refreshing always: Bool = false) async {
        provider = p
        // A saved provider here, or a new or changed one only once it has answered (saveProvider).
        followProvider(p)
        HTTP.shared.allowCleartext = p.allowCleartext
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { if let l = try? await Repo.liveGroups(p, .cache) { await self.setLive(l, for: p) } }
                group.addTask { if let f = try? await Repo.filmGroups(p, .cache) { await self.setFilms(f, for: p) } }
                group.addTask { if let s = try? await Repo.seriesGroups(p, .cache) { await self.setSeries(s, for: p) } }
            }
            guard provider == p else { return }
            savedListsRead = true
            // Old lists are fetched with telly on screen, not in a background launch: that's too
            // short-lived for big lists, which it would stop part-way (the overnight wake fetches
            // them itself: refreshListsOvernight).
            // Other devices' changes first, so the one episode check after the lists sees them.
            await syncNow()
            if always { await refresh() } else if !Device.inBackground, !(await refreshIfStale()) { await checkForNewEpisodes() }
        }
    }

    /**
     * Points Continue watching's saved stream addresses at [p]'s server and login. They keep the
     * ones they were saved with, so after a change of server they'd fail to play. Saved addresses
     * already broken that way are mended the next time the provider comes into use.
     */
    private func followProvider(_ p: Provider) {
        guard let move = Self.rebaser(p) else { return }
        if let activeId { Downloads.shared.follow(providerId: activeId, move: move) }
        let moved = history.map { entry in
            var e = entry
            e.items = e.items.map { var c = $0; c.url = move(c.url); return c }
            return e
        }
        guard moved != history else { return }
        history = moved
        keep("history", history)
    }

    /** Moves a saved stream address to [p]'s server and login; nil for a provider that isn't Xtream. */
    private static func rebaser(_ p: Provider) -> ((String) -> String)? {
        guard case let .xtream(_, server, username, password, _) = p, let url = try? Xtream.serverURL(server) else { return nil }
        return { Xtream.rebaseStreamURL($0, server: url, username: username, password: password) }
    }

    /** Fetches the lists again if they're old, or there are none; whether it did (and checked for new episodes). */
    @discardableResult private func refreshIfStale() async -> Bool {
        guard provider != nil, savedListsRead else { return false }
        guard live == nil || listsUpdatedAt.map({ nowMs() - $0 >= Self.listsStaleMs }) ?? true else { return false }
        await refresh()
        return true
    }

    // Each list is prepared off the main thread and only swapped in here; the list it replaces is
    // freed off the main thread too (freeing a big catalogue takes as long as building it).

    private func setLive(_ groups: [ItemGroup<Channel>], for p: Provider) async {
        let turn = catalogueTurn
        let c = await Task.detached(priority: .userInitiated) { Catalogue(groups) }.value
        guard provider == p, turn == catalogueTurn else { return }
        Self.letGo(liveCatalogue)
        liveCatalogue = c
    }

    private func setFilms(_ groups: [ItemGroup<Channel>], for p: Provider) async {
        let turn = catalogueTurn
        let starred = starredNames(.film)
        let (c, newest) = await Task.detached(priority: .userInitiated) { let c = Catalogue(groups); return (c, c.newest(in: starred)) }.value
        guard provider == p, turn == catalogueTurn else { return }
        Self.letGo(filmCatalogue)
        (filmCatalogue, starredFilms) = (c, newest)
        // Starred or unstarred while the list was being prepared.
        if starredNames(.film) != starred { updateStarredRow(.film) }
    }

    private func setSeries(_ groups: [ItemGroup<Series>], for p: Provider) async {
        let turn = catalogueTurn
        let starred = starredNames(.series)
        let (c, newest) = await Task.detached(priority: .userInitiated) { let c = Catalogue(groups); return (c, c.newest(in: starred)) }.value
        guard provider == p, turn == catalogueTurn else { return }
        Self.letGo(seriesCatalogue)
        (seriesCatalogue, starredSeries) = (c, newest)
        if starredNames(.series) != starred { updateStarredRow(.series) }
    }

    private func clearCatalogues() {
        catalogueTurn += 1
        savedListsRead = false
        let old = (liveCatalogue, filmCatalogue, seriesCatalogue)
        (liveCatalogue, filmCatalogue, seriesCatalogue) = (nil, nil, nil)
        (starredFilms, starredSeries) = (nil, nil)
        Self.letGo(old)
    }

    /** Frees [old] on a background thread: the caller must already have stopped using it. */
    private nonisolated static func letGo<T: Sendable>(_ old: T) {
        Task.detached(priority: .background) { withExtendedLifetime(old) {} }
    }

    /**
     * Fetches the lists again, one at a time, each shown as it arrives; an unchanged one is skipped.
     * [checkEpisodes] is off overnight: the episode checks can't be read with the phone locked.
     */
    func refresh(checkEpisodes: Bool = true) async {
        guard let p = provider, let id = activeId, refreshingFor != p else { return }
        // A refresh for the provider switched away from may still be running; this one replaces it.
        refreshing = true
        refreshingFor = p
        defer { if refreshingFor == p { refreshing = false; refreshingFor = nil } }
        loadError = nil
        var failure: Error?
        do {
            let fresh = try await Repo.liveGroups(p, .network)
            if let l = await Self.listToShow(fresh, showing: liveCatalogue != nil, saved: { try? await Repo.liveGroups(p, .cache) }) { await setLive(l, for: p) }
        } catch { failure = failure ?? error }
        guard provider == p else { return }
        do {
            let fresh = try await Repo.filmGroups(p, .network)
            if let f = await Self.listToShow(fresh, showing: filmCatalogue != nil, saved: { try? await Repo.filmGroups(p, .cache) }) { await setFilms(f, for: p) }
        } catch { failure = failure ?? error }
        guard provider == p else { return }
        do {
            let fresh = try await Repo.seriesGroups(p, .network)
            if let s = await Self.listToShow(fresh, showing: seriesCatalogue != nil, saved: { try? await Repo.seriesGroups(p, .cache) }) { await setSeries(s, for: p) }
        } catch { failure = failure ?? error }
        guard provider == p else { return }
        if let failure {
            // Only an error worth a screen when there's nothing saved to show instead.
            if live == nil { loadError = failure.localizedDescription }
        } else {
            meta.listsUpdated = (meta.listsUpdated ?? [:]).merging([id: nowMs()]) { $1 }
            meta.save()
        }
        if checkEpisodes { await checkForNewEpisodes() }
    }

    /**
     * What a refresh shows of one list: the fresh copy, or when the provider's list hasn't changed
     * (nil) and none of it is showing, the saved copy. A list that couldn't be read when telly
     * started would otherwise never be shown, however often it's refreshed.
     */
    static func listToShow<T>(_ fresh: T?, showing: Bool, saved: () async -> T?) async -> T? {
        if let fresh { return fresh }
        return showing ? nil : await saved()
    }

    // MARK: Overnight

    /**
     * The overnight wake, while downloads are waiting (Downloads.registerWake): fetches the lists of
     * the provider in use and saves them, so they're fresh in the morning. Only the lists, so it's
     * safe with the phone locked: My List, progress and sync wait for telly to be opened. Cancelled,
     * the saved lists stay as they were.
     */
    static func refreshListsOvernight() async {
        if let model = started {
            await model.refresh(checkEpisodes: false)
            return
        }
        // Not started (woken with the phone locked): straight to the saved lists. An M3U playlist
        // is left for when telly opens: it holds the login, so it's saved with complete protection.
        guard let meta = Store.read("meta", as: Meta.self), let id = meta.activeProvider,
              let text = Keychain.get("providers"),
              let saved = (try? JSONDecoder().decode([SavedProvider].self, from: Data(text.utf8)))?.first(where: { $0.id == id }),
              saved.provider.isXtream else { return }
        let p = saved.provider
        HTTP.shared.allowCleartext = p.allowCleartext
        do {
            _ = try await Repo.liveGroups(p, .network)
            _ = try await Repo.filmGroups(p, .network)
            _ = try await Repo.seriesGroups(p, .network)
        } catch { return }
        guard !Task.isCancelled else { return }
        // Read again: telly may have been opened meanwhile.
        var updated = Store.read("meta", as: Meta.self) ?? meta
        updated.listsUpdated = (updated.listsUpdated ?? [:]).merging([id: nowMs()]) { $1 }
        updated.save()
    }

    // MARK: Provider

    /** Checks [p] with the provider, then saves it: in place of [editing], or as a new provider
     *  that becomes the one in use. Throws a readable error. */
    func saveProvider(_ p: Provider, editing: String? = nil) async throws {
        if providers.contains(where: { $0.id != editing && $0.provider.syncIdentity == p.syncIdentity }) {
            throw ProviderError("You've already added this provider.")
        }
        HTTP.shared.allowCleartext = p.allowCleartext
        do {
            try await Repo.verify(p)
        } catch {
            if let current = provider { HTTP.shared.allowCleartext = current.allowCleartext }
            throw error
        }
        var list = providers
        let saved: SavedProvider
        if let editing, let i = list.firstIndex(where: { $0.id == editing }) {
            // A new server or login means new lists: the old ones go.
            if list[i].provider.syncIdentity != p.syncIdentity {
                CatalogCache.clear(for: list[i].provider)
            }
            list[i].provider = p
            list[i].changedAt = nowMs()
            saved = list[i]
        } else {
            saved = SavedProvider(id: Self.newProviderId(), provider: p, changedAt: nowMs())
            list.append(saved)
        }
        saveProviders(list)
        if saved.id == activeId {
            // Changed details (a new password, say) mean fresh lists, however recent the saved ones.
            clearCatalogues()
            await use(p, refreshing: true)
        } else if editing == nil {
            // A new provider comes into use; editing another one leaves the one in use alone.
            page = .home
            await activate(saved)
        } else if let move = Self.rebaser(p) {
            // Its downloads carry on overnight without it in use, so they follow now (its history, once it's in use).
            Downloads.shared.follow(providerId: saved.id, move: move)
        }
    }

    /** Removes a provider from this device, with its lists and everything watched with it. */
    func removeProvider(_ id: String) async {
        guard let gone = providers.first(where: { $0.id == id }), player == nil else { return }
        saveProviders(providers.filter { $0.id != id })
        // Its history holds stream URLs, which carry the login.
        Records.delete(id)
        CatalogCache.clear(for: gone.provider)
        Downloads.shared.removeAll(providerId: id)
        guard id == activeId else { return }
        if let next = providers.first {
            page = .home
            await activate(next)
        } else {
            (favourites, progress, history, ledger) = ([], [:], [], SyncLedger())
            starredCategories = []
            activeId = nil
            meta.activeProvider = nil
            meta.save()
            provider = nil
            clearCatalogues()
        }
    }

    func setAllowCleartext(_ allow: Bool) {
        guard let p = provider?.with(allowCleartext: allow), let id = activeId,
              let i = providers.firstIndex(where: { $0.id == id }) else { return }
        var list = providers
        list[i].provider = p
        list[i].changedAt = nowMs()
        saveProviders(list)
        provider = p
        HTTP.shared.allowCleartext = allow
    }

    func clearSavedData() async {
        CatalogCache.clearAll()
        if let id = activeId { meta.listsUpdated?[id] = nil }
        meta.save()
        await refresh()
    }

    // MARK: Lookups

    func liveChannel(_ id: String) -> Channel? { liveCatalogue?.byId[id] }
    func film(_ id: String) -> Channel? { filmCatalogue?.byId[id] }
    func seriesItem(_ id: String) -> Series? { seriesCatalogue?.byId[id] }

    /** What Search shows for a query. */
    struct Found: Sendable {
        var query = ""
        var live: [Channel] = []
        var films: [Channel] = []
        var series: [Series] = []
        var isEmpty: Bool { live.isEmpty && films.isEmpty && series.isEmpty }
    }

    /** Searches every list off the main thread, so typing never waits for it. */
    func search(_ query: String) async -> Found { await Self.search(query, liveCatalogue, filmCatalogue, seriesCatalogue) }

    private nonisolated static func search(_ query: String, _ live: Catalogue<Channel>?, _ films: Catalogue<Channel>?,
                                           _ series: Catalogue<Series>?) async -> Found {
        Found(query: query, live: live?.search(query) ?? [], films: films?.search(query) ?? [], series: series?.search(query) ?? [])
    }

    /** Newest first, from the starred categories, or from every one while none is starred (worked out once per update). */
    func recentlyAdded(films n: Int = 24) -> [Channel] { Array((starredFilms ?? filmCatalogue?.newest ?? []).prefix(n)) }

    func recentlyUpdatedSeries(_ n: Int = 24) -> [Series] { Array((starredSeries ?? seriesCatalogue?.newest ?? []).prefix(n)) }

    /** The live group a channel belongs to, for zapping. */
    func liveGroup(of c: Channel) -> [Channel] { live?.first { $0.name == c.group }?.items ?? [c] }

    // MARK: Starred categories

    func isStarred(_ kind: FavKind, _ category: String) -> Bool { starredCategories.contains(favKey(kind, category)) }

    /** Stars a category, or takes its star away: starred ones come first in the lists and fill Home's new rows. */
    func toggleStar(_ kind: FavKind, _ category: String) {
        let key = favKey(kind, category)
        if starredCategories.contains(key) { starredCategories.removeAll { $0 == key } } else { starredCategories.append(key) }
        keep("starred-categories", starredCategories)
        updateStarredRow(kind)
    }

    private func starredNames(_ kind: FavKind) -> Set<String> {
        let prefix = favKey(kind, "")
        return Set(starredCategories.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    /** Works out Home's new row again after a star changed, off the main thread; the last change wins. */
    private func updateStarredRow(_ kind: FavKind) {
        let names = starredNames(kind)
        switch kind {
        case .film:
            guard let list = filmCatalogue else { return }
            Task {
                let newest = await Task.detached(priority: .userInitiated) { list.newest(in: names) }.value
                if filmCatalogue?.version == list.version, starredNames(kind) == names { starredFilms = newest }
            }
        case .series:
            guard let list = seriesCatalogue else { return }
            Task {
                let newest = await Task.detached(priority: .userInitiated) { list.newest(in: names) }.value
                if seriesCatalogue?.version == list.version, starredNames(kind) == names { starredSeries = newest }
            }
        default: break
        }
    }

    // MARK: My List

    func isFavourite(_ kind: FavKind, _ id: String) -> Bool { favourites.contains(favKey(kind, id)) }

    func toggleFavourite(_ kind: FavKind, _ id: String) {
        let key = favKey(kind, id)
        let on = !favourites.contains(key)
        favourites = on ? [key] + favourites : favourites.filter { $0 != key }
        keep("favourites", favourites)
        ledger.list[key] = .init(at: nowMs(), on: on)
        keep("sync-ledger", ledger)
        syncSoon()
    }

    /** My List's films and series, the watched after the rest (PLAYBACK.md, Watched titles). */
    func favouriteItems() -> (live: [Channel], films: [Channel], series: [Series]) {
        var l: [Channel] = [], f: [Channel] = [], s: [Series] = []
        for key in PlaybackRules.myListOrder(favourites, watched: { ledger.watched[$0]?.on == true }) {
            guard let colon = key.firstIndex(of: ":") else { continue }
            let kind = key[..<colon], id = String(key[key.index(after: colon)...])
            switch kind {
            case "live": if let c = liveChannel(id) { l.append(c) }
            case "film": if let c = film(id) { f.append(c) }
            case "series": if let x = seriesItem(id) { s.append(x) }
            default: break
            }
        }
        return (l, f, s)
    }

    // MARK: Progress and history

    func progressOf(_ url: String) -> Progress? {
        let key = Playback.progressKey(url)
        return progress[key].map { var p = $0; p.film = PlaybackRules.isFilm(progressKey: key); return p }
    }

    func saveProgress(_ url: String, position: Double, duration: Double) {
        guard duration > 0, duration.isFinite else { return }
        let key = Playback.progressKey(url)
        let p = Progress(position: min(max(position, 0), duration).rounded(), duration: duration.rounded(), at: nowMs())
        progress[key] = p
        if let id = Playback.filmId(progressKey: key), PlaybackRules.watched(position: p.position, duration: p.duration, film: true) { filmWatched(id) }
        keep("progress", progress)
    }

    /**
     * Removes watched episodes' downloads (if the user chose that): when telly opens, after a sync,
     * and as the player moves on, but never the episode [playing] (Downloads.removeWatched).
     */
    func clearWatchedDownloads(playing: String? = nil) {
        Downloads.shared.removeWatched(activeId, playing: playing) { progressOf($0)?.finished == true }
    }

    // MARK: Watched titles

    func isWatched(_ kind: FavKind, _ id: String) -> Bool { ledger.watched[favKey(kind, id)]?.on == true }

    /** Records a film as watched; the first time, one in My List leaves it (PLAYBACK.md, Watched titles). */
    private func filmWatched(_ id: String) {
        let key = favKey(.film, id)
        guard ledger.watched[key]?.on != true else { return }
        setWatched(key, true)
        if PlaybackRules.leavesMyList(kind: FavKind.film.rawValue), favourites.contains(key) { toggleFavourite(.film, id) }
    }

    private func setWatched(_ key: String, _ on: Bool, episode: String = "") {
        ledger.watched[key] = .init(at: nowMs(), on: on, episode: episode)
        keep("sync-ledger", ledger)
        syncSoon()
    }

    /**
     * Records films whose saved progress is watched but aren't in the record yet (on opening and
     * after a sync): at first, and any left in their credits under an earlier rule. Series follow
     * from the episode check.
     */
    private func seedWatched() {
        var changed = false
        for (k, p) in progress {
            guard let id = Playback.filmId(progressKey: k), PlaybackRules.watched(position: p.position, duration: p.duration, film: true),
                  ledger.watched[favKey(.film, id)] == nil else { continue }
            ledger.watched[favKey(.film, id)] = .init(at: p.at, on: true)
            changed = true
        }
        if changed { keep("sync-ledger", ledger) }
    }

    /** Continue watching: history with something left to watch (PLAYBACK.md). */
    var continueWatching: [LastWatched] {
        history.filter { $0.shownInContinue(progressOf) }
    }

    func seriesHistory(_ seriesId: String) -> LastWatched? { history.first { $0.seriesId == seriesId } }

    /** Continue watching follows once it has played long enough (the player calls [recordWatching]). */
    func play(_ req: PlayRequest) {
        Downloads.shared.watching = true
        if player == nil { playingSince = Date() }
        player = req
    }

    /**
     * Called once something has played for 30 s (live TV at once), and again for each episode after,
     * so "pick up" always lands right, and a brief play doesn't move it (PLAYBACK.md).
     */
    func recordWatching(_ req: PlayRequest, index: Int) {
        history = history.remembering(LastWatched(heading: req.heading, live: req.live, index: index, items: req.items,
                                                  seriesId: req.seriesId, art: req.art, at: nowMs()))
        keep("history", history)
        // Moving on to the next episode: the one before may now go.
        clearWatchedDownloads(playing: req.items[index].url)
    }

    /** Plays a history entry: the next episode if the last one reached its credits. */
    func resume(_ h: LastWatched) {
        play(PlayRequest(heading: h.heading, live: h.live, items: h.items, index: h.continueIndex(progressOf), seriesId: h.seriesId, art: h.art))
    }

    func removeFromHistory(_ h: LastWatched) {
        history.removeAll { $0.slot == h.slot }
        keep("history", history)
        ledger.removed[h.slot] = nowMs()
        keep("sync-ledger", ledger)
        syncSoon()
    }

    /** Forgets every position and Continue watching (My List stays). With sync on, on every linked device too. */
    func clearProgress() {
        progress = [:]
        history = []
        ledger.removed = [:]
        ledger.watched = [:]
        ledger.cleared = nowMs()
        keep("progress", progress)
        keep("history", history)
        keep("sync-ledger", ledger)
        Task { await syncNow(force: true) }
    }

    /** Leaving the player shares what was watched, and looks for new episodes of anything finished. */
    func closePlayer() {
        player = nil
        if let since = playingSince { Plus.shared.watched(seconds: Date().timeIntervalSince(since)) }
        playingSince = nil
        clearWatchedDownloads()
        Downloads.shared.watching = false
        Task {
            await syncNow(force: true)
            await checkForNewEpisodes()
        }
    }

    // MARK: New episodes

    @ObservationIgnored private var checkingEpisodes = false
    /** Asked for while a check ran: another pass straight after it, for these series (or all). */
    @ObservationIgnored private var checkQueued = false
    @ObservationIgnored private var checkNextAll = false
    @ObservationIgnored private var checkNextSeries: Set<String> = []
    /** Episodes a series' page has just fetched, for its check to use instead of fetching again. */
    @ObservationIgnored private var fetchedByPage: [String: SeriesData] = [:]

    /** A series' page has fetched its episodes: Continue watching and its record follow straight away. */
    func seriesPageFetched(_ series: Series, _ data: SeriesData) async {
        fetchedByPage[series.id] = data
        await checkForNewEpisodes(only: [series.id])
        fetchedByPage[series.id] = nil
    }

    /**
     * Brings back series watched to the end of what they had, once the provider adds more: at the
     * next episode not yet watched, marked "New episodes" when they arrived after it was watched.
     * Each series is only fetched again after the provider has changed it, daily, or to record it as
     * watched (PLAYBACK.md). [only]: just these series, the ones a sync changed. Asked for while a
     * check runs, it runs once more after it, rather than twice at once.
     */
    func checkForNewEpisodes(only: Set<String>? = nil) async {
        if checkingEpisodes {
            checkQueued = true
            if let only { checkNextSeries.formUnion(only) } else { checkNextAll = true }
            return
        }
        checkingEpisodes = true
        defer { checkingEpisodes = false }
        var only = only
        while true {
            await checkEpisodes(only: only)
            guard checkQueued else { break }
            only = checkNextAll ? nil : checkNextSeries
            (checkQueued, checkNextAll, checkNextSeries) = (false, false, [])
        }
    }

    private func checkEpisodes(only: Set<String>?) async {
        guard let p = provider, let id = activeId, series != nil else { return }
        var checks = Store.read("episode-checks-\(id)", as: [String: NewEpisodes.Check].self) ?? [:]
        // Episodes finished here or on a linked device count alike.
        let watched = { (e: Channel) in self.progressOf(e.url)?.finished == true }
        for entry in history where !entry.live && !entry.isFilm && !entry.shownInContinue(progressOf) {
            guard let sid = entry.seriesId, only?.contains(sid) ?? true, let show = seriesItem(sid) else { continue }
            let key = favKey(.series, sid), mark = ledger.watched[key]
            let recorded = mark?.on == true && mark?.episode == entry.current.id
            // What the series' page fetched is used whether due or not: it costs nothing.
            let page = fetchedByPage[sid]
            guard page != nil || NewEpisodes.due(show, checked: checks[sid], now: nowMs()) || !recorded else { continue }
            var data = page
            if data == nil { data = try? await Repo.seriesData(p, show, .network) }
            guard let data, provider == p else { continue }
            checks[sid] = NewEpisodes.Check(added: show.added, at: nowMs())
            let (next, upTo) = NewEpisodes.afterWatched(data.seasons, entry.current.id, watched: watched)
            guard let (season, i) = next else {
                if !(mark?.on == true && mark?.episode == upTo) { setWatched(key, true, episode: upTo) }
                // Watched further on another device: Continue watching's entry follows, still out of the row.
                if upTo != entry.current.id, let season = data.seasons.first(where: { $0.episodes.contains { $0.id == upTo } }) {
                    var on = entry
                    on.items = season.episodes
                    on.index = season.episodes.firstIndex { $0.id == upTo } ?? 0
                    on.newEpisodes = nil
                    history = history.map { $0.slot == entry.slot ? on : $0 }
                    keep("history", history)
                }
                continue
            }
            if mark?.on == true { setWatched(key, false) }
            // Never moved to the front: Continue watching leads with what was last watched.
            var back = entry
            back.items = season.episodes
            back.index = i
            back.newEpisodes = NewEpisodes.isNew(episodeAdded: season.episodes[i].added, seriesAdded: show.added, watchedAt: entry.at)
            history = history.map { $0.slot == entry.slot ? back : $0 }
            keep("history", history)
        }
        // Watched series that Continue watching's short history has let go: brought back the same way.
        for (key, mark) in ledger.watched where mark.on && key.hasPrefix("series:") {
            let sid = String(key.dropFirst("series:".count))
            let page = fetchedByPage[sid]
            guard only?.contains(sid) ?? true, !history.contains(where: { $0.seriesId == sid }), let show = seriesItem(sid),
                  page != nil || NewEpisodes.due(show, checked: checks[sid], now: nowMs()) else { continue }
            var data = page
            if data == nil { data = try? await Repo.seriesData(p, show, .network) }
            guard let data, provider == p else { continue }
            checks[sid] = NewEpisodes.Check(added: show.added, at: nowMs())
            let (next, upTo) = NewEpisodes.afterWatched(data.seasons, mark.episode, watched: watched)
            guard let (season, i) = next else {
                if upTo != mark.episode { setWatched(key, true, episode: upTo) }
                continue
            }
            setWatched(key, false)
            let back = LastWatched(heading: show.name, live: false, index: i, items: season.episodes, seriesId: sid, art: show.cover,
                                   at: mark.at, newEpisodes: NewEpisodes.isNew(episodeAdded: season.episodes[i].added, seriesAdded: show.added, watchedAt: mark.at))
            history = (history + [back]).sorted { $0.at > $1.at }
            keep("history", history)
        }
        Store.write("episode-checks-\(id)", checks)
    }

    func saveSettings() { Store.write("settings", settings) }

    /** Saves one of the active provider's records. */
    private func keep<T: Encodable>(_ base: String, _ value: T) {
        guard let id = activeId else { return }
        Store.write(Records.name(base, id), value)
    }

    // MARK: Plays

    func playChannel(_ c: Channel, in group: [Channel]? = nil) {
        let items = group ?? liveGroup(of: c)
        play(PlayRequest(heading: Playback.liveHeading, live: true, items: items, index: max(0, items.firstIndex { $0.id == c.id } ?? 0)))
    }

    func playFilm(_ f: Channel, fromStart: Bool = false) {
        play(PlayRequest(heading: Playback.film, live: false, items: [f], index: 0, art: f.logo, startAt: fromStart ? 0 : nil))
    }

    func playEpisode(_ s: Series, _ episodes: [Channel], _ index: Int, fromStart: Bool = false) {
        play(PlayRequest(heading: s.name, live: false, items: episodes, index: index, seriesId: s.id, art: s.cover, startAt: fromStart ? 0 : nil))
    }

    /**
     * Downloads, as a page: with telly Plus, for an Xtream provider. Without it, only while some are
     * saved, so they can still be watched and deleted.
     */
    var downloadsShown: Bool {
        Downloads.available && provider?.isXtream == true && (Plus.shared.unlocked || !Downloads.shared.items(for: activeId).isEmpty)
    }

    // MARK: Sync

    /**
     * A link the system opened (the Camera app, a message, a web page): ignored. Every telly code
     * hands over a household's code or a provider login, or joins this device to someone's
     * household, so it's only acted on when telly's own scanner read it off a screen in front of
     * the person (see [scanned]). `tv.gettelly.app` is never registered as a universal link.
     */
    func open(_ url: URL) {}

    /** What telly's own scanner read: asks before doing anything. False if it isn't a telly code. */
    func scanned(_ text: String) -> Bool {
        guard let code = ScannedCode.parse(text) else { return false }
        // This household's own code: nothing to do.
        if case let .link(c) = code, c == sync?.code { return true }
        scannedCode = code
        return true
    }

    /**
     * Joins the household an add code or a `telly://sync` code is for, once the person said yes.
     * An add code's box is collected now (it can only be collected once). Without telly Plus, and
     * with a household that hasn't got it either, the code waits while telly Plus is offered.
     */
    func joinHousehold(_ code: ScannedCode) async throws {
        if scannedCode == code { scannedCode = nil }
        let linkCode: String
        switch code {
        case let .joinHousehold(join):
            guard let found = try await SyncClient.collectJoin(sync?.relay ?? Self.relay, join) else {
                throw SyncError(message: "That code has been used or has run out. Show a new one on your TV and scan it again.")
            }
            linkCode = found
        case let .link(found):
            linkCode = found
        case .addDevice:
            return
        }
        if sync?.code == linkCode { return }
        do {
            try await startSync(code: linkCode)
        } catch where !Plus.shared.unlocked {
            joinAfterPlus = linkCode
            Plus.shared.offered = .household
        }
    }

    /** Linking another device here would start a household, which needs telly Plus first. */
    var linkingNeedsPlus: Bool { sync == nil && !Plus.shared.unlocked }

    /**
     * Answers a device whose join QR code was scanned: with this household's code if [link], and
     * the saved provider [providerId] if given, in one sealed message. Not linked yet, this device
     * starts a household first (that's telly Plus). The provider's login is read from the Keychain
     * only now, as it's sent.
     */
    func sendJoin(_ join: SyncJoin, link: Bool, providerId: String?) async throws {
        var provider: Provider?
        if let providerId {
            guard join.takesProvider else { throw SyncError(message: "That device can't take a provider. Update telly on it first.") }
            guard let saved = Keychain.get("providers").flatMap({ try? JSONDecoder().decode([SavedProvider].self, from: Data($0.utf8)) })?
                .first(where: { $0.id == providerId })
            else { throw SyncError(message: "That provider isn't saved on this \(Device.name) any more.") }
            guard let sendable = SyncJoin.sendable(saved.provider) else { throw SyncError(message: "That provider's details are too long to send.") }
            provider = sendable
        }
        var code: String?
        if link {
            if sync == nil {
                guard Plus.shared.unlocked else { throw SyncError(message: "Sync is part of telly Plus.") }
                try await startSync(code: nil)
            }
            code = sync?.code
        }
        guard code != nil || provider != nil else { return }
        try await SyncClient.sendJoin(sync?.relay ?? Self.relay, join, code: code, provider: provider)
    }

    /** Starts a new household with a fresh code, or joins one with [code]. Throws a readable error. */
    func startSync(code: String?) async throws {
        guard let normal = code.map(SyncCrypto.normaliseCode) ?? SyncCrypto.newCode() else {
            throw SyncError(message: "That code isn't right: it's 16 letters and numbers, like ABCD-EFGH-JKMN-PQRS.")
        }
        let config = SyncConfig(code: normal, device: sync?.device ?? SyncCrypto.newDeviceId(), relay: Self.relay)
        // Joining a household that has telly Plus (bought on a TV, say) opens it here too.
        if !Plus.shared.unlocked, code != nil { await checkHouseholdPlus(config) }
        guard Plus.shared.unlocked else { throw SyncError(message: "Sync is part of telly Plus.") }
        Keychain.set("sync", String(decoding: try JSONEncoder().encode(config), as: UTF8.self))
        sync = config
        syncedAt = nil
        plusShown = nil
        await syncNow(force: true)
        if let error = syncError {
            Keychain.delete("sync")
            sync = nil
            // Not in the household after all (it's full, say), so not its telly Plus either.
            Plus.shared.setHousehold(until: nil)
            throw SyncError(message: error)
        }
        householdChanged()
    }

    /**
     * After an App Store purchase or restore: the household owns telly Plus. A code that was waiting
     * for it (an add code, a typed link code) joins its household; otherwise, with no household yet,
     * one is made. Then the signed purchase goes to the relay (`PUT /v1/{mb}/plus`) before telly
     * says it's on. If the relay can't be reached, telly still says so (the purchase is Apple's, and
     * it unlocks this device) and shows the relay again quietly until it's taken.
     */
    func attachPlus() async {
        guard Plus.shared.unlocked else { return }
        if let code = joinAfterPlus {
            joinAfterPlus = nil
            do { try await startSync(code: code) } catch { syncError = (error as? SyncError)?.message ?? error.localizedDescription }
        }
        if sync == nil { try? await startSync(code: nil) }
        if await !showPlus() { retryShowingPlus() }
        plusTurnedOn = true
        // A TV's code lasts 10 minutes: within that, its sheet comes back to finish adding it.
        if let waiting = addAfterPlus, Date().timeIntervalSince(waiting.at) < 9 * 60 { scannedCode = .addDevice(waiting.join) }
        addAfterPlus = nil
    }

    /**
     * Shows the relay this Apple Account's purchase for the household, once per purchase or renewal,
     * and then asks what it has for the household. False if the relay couldn't be told.
     */
    @discardableResult
    private func showPlus() async -> Bool {
        guard let config = sync, let signed = Plus.shared.signedTransaction else { return true }
        if signed != plusShown {
            guard (try? await SyncClient.showPlus(config.relay, SyncCrypto.deriveKeys(config.code), signedTransaction: signed)) != nil else { return false }
            plusShown = signed
        }
        await checkHouseholdPlus(config)
        return true
    }

    /** Tries the relay again a few times over the next quarter of an hour, saying nothing. */
    private func retryShowingPlus() {
        plusRetry?.cancel()
        plusRetry = Task {
            for wait in [10, 30, 120, 600] {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                if await showPlus() { return }
            }
        }
    }

    // MARK: iCloud Keychain

    /** Turns keeping the link code in iCloud Keychain on or off. Off takes it off every device. */
    func keepCodeInICloud(_ on: Bool) {
        #if os(iOS)
        keepsCodeInICloud = on
        UserDefaults.standard.set(on, forKey: Self.iCloudKey)
        UserDefaults.standard.set(true, forKey: Self.iCloudAskedKey)
        if on, let code = sync?.code { ICloudLinkCode.set(code) } else if !on { ICloudLinkCode.delete() }
        #endif
    }

    /** "Not now" to the one-time question: asked, and nothing else changes (another device's copy stays). */
    func notNowForICloud() {
        UserDefaults.standard.set(true, forKey: Self.iCloudAskedKey)
    }

    /**
     * With no household here, and a link code in iCloud Keychain that another of this Apple
     * Account's devices keeps there: joins it, quietly. Not after this device stopped syncing. A
     * household without telly Plus is left for later.
     */
    func joinFromICloud() async {
        #if os(iOS)
        guard sync == nil, !UserDefaults.standard.bool(forKey: Self.iCloudLeftKey), let code = ICloudLinkCode.get() else { return }
        guard (try? await startSync(code: code)) != nil else { return }
        // It came from iCloud Keychain, so the person agreed to keep it there.
        keepsCodeInICloud = true
        UserDefaults.standard.set(true, forKey: Self.iCloudKey)
        UserDefaults.standard.set(true, forKey: Self.iCloudAskedKey)
        #endif
    }

    /** After joining or making a household: keeps iCloud Keychain's copy current, or asks once. */
    private func householdChanged() {
        #if os(iOS)
        UserDefaults.standard.removeObject(forKey: Self.iCloudLeftKey)
        if keepsCodeInICloud, let code = sync?.code { ICloudLinkCode.set(code) }
        else if !UserDefaults.standard.bool(forKey: Self.iCloudAskedKey) { askAboutICloud = true }
        #endif
    }

    /** Takes this iPad out of sync: its copy leaves the relay; the other devices keep theirs. */
    func stopSync() async {
        guard let config = sync else { return }
        Keychain.delete("sync")
        sync = nil
        syncError = nil
        syncedAt = nil
        Plus.shared.setHousehold(until: nil)
        // The other devices keep the household, and iCloud Keychain's copy with it; this one stops
        // keeping it, and doesn't join again by itself.
        keepsCodeInICloud = false
        UserDefaults.standard.set(false, forKey: Self.iCloudKey)
        UserDefaults.standard.set(true, forKey: Self.iCloudLeftKey)
        try? await SyncClient.leave(config.relay, SyncCrypto.deriveKeys(config.code), device: config.device)
    }

    /** After small changes (My List, removals): soon, but once for a burst of them. */
    private func syncSoon() {
        syncSoonTask?.cancel()
        syncSoonTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { await syncNow(force: true) }
        }
    }

    /** Coming back to the front. */
    func becameActive() {
        Task {
            // A link code another of this Apple Account's devices put in iCloud Keychain since.
            await joinFromICloud()
            await syncNow()
            // Lists that went old while telly was in the background, or weren't fetched when it was woken there.
            await refreshIfStale()
        }
    }

    /**
     * Fetches the other devices' changes, takes in what's newer and shares the result: a section for
     * each saved provider, matched to other devices' by provider tag. The provider in use takes in
     * everything; the others take in progress, My List and removals now, and Continue watching
     * when they're next in use (resolving it needs their lists). Never during playback.
     */
    func syncNow(force: Bool = false) async {
        guard let config = sync, !syncBusy, player == nil else { return }
        // Without a provider there's nothing to sync.
        guard activeId != nil else { return }
        if !force, let at = syncedAt, nowMs() - at < Self.syncGapMs { return }
        // Without telly Plus a linked device keeps its link and its copy, and waits for it to come
        // back: bought here, or by the household elsewhere (the relay says).
        if !Plus.shared.unlocked { await checkHouseholdPlus(config) }
        guard Plus.shared.unlocked else { return }
        syncBusy = true
        syncError = nil
        defer { syncBusy = false }
        do {
            let now = nowMs()
            let keys = SyncCrypto.deriveKeys(config.code)
            // The household's telly Plus, shown to the relay once per purchase or renewal. A refusal
            // isn't this sync's error: if the relay needs it, the sync itself says so.
            if let signed = Plus.shared.signedTransaction, signed != plusShown {
                if (try? await SyncClient.showPlus(config.relay, keys, signedTransaction: signed)) != nil { plusShown = signed }
            }
            var locals: [String: (id: String, local: SyncLocal.Local)] = [:]
            for saved in providers {
                let tag = SyncCrypto.providerTag(keys, identity: saved.provider.syncIdentity)
                let r = saved.id == activeId ? Records.Set(favourites: favourites, progress: progress, history: history, ledger: ledger)
                                             : Records.load(saved.id)
                locals[tag] = (saved.id, SyncLocal.Local(progress: r.progress, history: r.history, favourites: r.favourites, ledger: r.ledger))
            }
            // A version 1 parcel doesn't say whose it is, so it's read as this device's provider only
            // when there's just the one. With several, it's read as nothing: taken as the provider in
            // use, a Fire TV's My List would turn up under every provider switched to.
            let current = providers.count == 1 ? locals.first(where: { $0.value.id == activeId })?.key ?? "0000000000000000" : "0000000000000000"
            let own = SyncBundle(at: now, sections: locals.mapValues { SyncLocal.toParcel($0.local, now: now) })
            let merged = try await SyncClient.syncOnce(config.relay, keys, device: config.device, own: own, current: current, now: now)
            guard sync == config else { return }
            for (tag, entry) in locals {
                guard let section = merged.sections[tag] else { continue }
                let isActive = entry.id == activeId
                let next = await SyncLocal.apply(entry.local, section) { isActive ? await self.resolve($0) : nil }
                let r = Records.Set(favourites: next.favourites, progress: next.progress, history: next.history, ledger: next.ledger)
                if !isActive {
                    if providers.contains(where: { $0.id == entry.id }) { Records.save(entry.id, r) }
                    continue
                }
                // Playback (or a switch of provider) may have started meanwhile; its own saves win.
                guard player == nil, entry.id == self.activeId else { continue }
                let changed = Self.seriesChanged(from: (progress, history, ledger.watched), to: r)
                (progress, history, favourites, ledger) = (r.progress, r.history, r.favourites, r.ledger)
                Records.save(entry.id, r)
                seedWatched()
                // Episodes watched on a linked device.
                clearWatchedDownloads()
                // A series watched to the end there is recorded here, without waiting for a refresh.
                if !changed.isEmpty { Task { await self.checkForNewEpisodes(only: changed) } }
            }
            syncedAt = nowMs()
            await checkHouseholdPlus(config)
        } catch {
            syncError = (error as? SyncError)?.message ?? "Couldn't reach the sync relay."
            // Turned away by the household (full, or gone): its telly Plus isn't this device's.
            if (error as? SyncError)?.outside == true { Plus.shared.setHousehold(until: nil) }
        }
    }

    /** Asks the relay about the household's telly Plus. A failure leaves what's known. */
    private func checkHouseholdPlus(_ config: SyncConfig) async {
        do {
            let p = try await SyncClient.plus(config.relay, SyncCrypto.deriveKeys(config.code), device: config.device)
            Plus.shared.setHousehold(until: p.until, store: p.store)
        } catch {}
    }

    /**
     * The series a sync changed something of: their Continue watching entry, progress on one of its
     * episodes, or their watched record. Only these need the episode check after it.
     */
    static func seriesChanged(from old: (progress: [String: Progress], history: [LastWatched], watched: [String: SyncParcel.Watched]),
                              to new: Records.Set) -> Set<String> {
        var ids = Set<String>()
        let before = Dictionary(old.history.map { ($0.slot, $0) }, uniquingKeysWith: { a, _ in a })
        for h in new.history where !h.live && !h.isFilm {
            guard let sid = h.seriesId else { continue }
            let progressChanged = h.items.contains { e in
                let k = Playback.progressKey(e.url)
                return new.progress[k] != old.progress[k]
            }
            if before[h.slot] != h || progressChanged { ids.insert(sid) }
        }
        for (k, v) in new.ledger.watched where k.hasPrefix("series:") && old.watched[k] != v { ids.insert(String(k.dropFirst("series:".count))) }
        return ids
    }

    /** A shared history entry as one this device can play, from its own lists and login. */
    private func resolve(_ e: SyncEntry) async -> LastWatched? {
        switch e.kind {
        case .film:
            guard let f = film(e.id) else { return nil }
            return LastWatched(heading: Playback.film, live: false, index: 0, items: [f], art: f.logo, at: e.at)
        case .live:
            guard let c = liveChannel(e.id) else { return nil }
            let items = liveGroup(of: c)
            return LastWatched(heading: Playback.liveHeading, live: true, index: max(0, items.firstIndex { $0.id == c.id } ?? 0), items: items, at: e.at)
        case .series:
            guard let sid = e.series, let s = seriesItem(sid), let p = provider else { return nil }
            var data = try? await Repo.seriesData(p, s, .cache)
            // A copy saved before that episode arrived doesn't have it: the series is fetched again.
            if data?.seasons.contains(where: { $0.episodes.contains { $0.id == e.id } }) != true,
               let fresh = try? await Repo.seriesData(p, s, .network) { data = fresh }
            for season in data?.seasons ?? [] {
                if let i = season.episodes.firstIndex(where: { $0.id == e.id }) {
                    return LastWatched(heading: s.name, live: false, index: i, items: season.episodes, seriesId: s.id, art: s.cover, at: e.at)
                }
            }
            return nil
        }
    }
}

private extension Result where Failure == Error {
    static func of(_ body: () async throws -> Success) async -> Result {
        do { return .success(try await body()) } catch { return .failure(error) }
    }
    var failure: Error? { if case let .failure(e) = self { return e }; return nil }
}

/** "2 hours ago" style. */
func ago(_ ms: Double?, now: Double = Date().timeIntervalSince1970 * 1000) -> String {
    guard let ms else { return "never" }
    let m = Int(((now - ms) / 60_000).rounded())
    if m < 1 { return "just now" }
    if m < 60 { return "\(m) min ago" }
    let h = Int((Double(m) / 60).rounded())
    if h < 24 { return "\(h) hour\(h == 1 ? "" : "s") ago" }
    let d = Int((Double(h) / 24).rounded())
    return "\(d) day\(d == 1 ? "" : "s") ago"
}
