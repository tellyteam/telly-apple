import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case home = "Home", search = "Search", live = "Live TV", films = "Films", series = "Series", myList = "My List", downloads = "Downloads", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .live: return "tv"
        case .films: return "film"
        case .series: return "rectangle.stack"
        case .myList: return "heart"
        case .downloads: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    @State private var linkError: String?
    /** What adding a device did, once its sheet has closed. */
    @State private var added: String?
    /** What the join sheet did, acted on once it has closed. */
    @State private var joinOutcome: JoinOutcome?
    /** See browseLayout: the window, measured here once for every page. */
    @State private var browse = false
    /** The sidebar: hidden until asked for in the browse layout, docked otherwise. */
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var app = app
        Group {
            if !app.ready {
                Wordmark(height: 62).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if app.provider == nil {
                FirstRunView()
            } else if compact || Device.phone {
                PhoneTabs()
            } else {
                NavigationSplitView(columnVisibility: $columns) {
                    List(selection: $app.page) {
                        ForEach(sections) { s in Label(s.rawValue, systemImage: s.icon).tag(s) }
                    }
                    // The wordmark, as large as on Fire TV and Mac, in place of a small bar title.
                    .safeAreaInset(edge: .top, spacing: 0) {
                        Wordmark(height: 38)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 12)
                    }
                    .inlineTitle()
                    .safeAreaInset(edge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            // Beside Downloads and Settings: lists are otherwise fetched only when 12 hours old.
                            Button { Task { await app.refresh() } } label: {
                                Label(app.refreshing ? "Updating your lists…" : "Refresh lists", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .disabled(app.refreshing)
                            if app.providers.count > 1 { providerSwitcher }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                } detail: {
                    NavigationStack {
                        // One dark-slate background on every page, as on the Mac and Fire TV.
                        page(app.page ?? .home)
                            .scrollContentBackground(.hidden)
                            .background(Theme.background.ignoresSafeArea())
                    }
                        .id(app.page)
                }
                // Once a page is picked in the browse layout, the sidebar is out of its way.
                .onChange(of: app.page) { if browse { columns = .detailOnly } }
                #if DEBUG
                .onAppear { if let p = DevHooks.env["TELLY_DEV_PAGE"].flatMap({ v in Page.allCases.first { $0.rawValue.lowercased() == v } }) { app.page = p } }
                #endif
                #if os(macOS)
                // Under the player, the pages take no clicks, keys or focus: AppKit-backed lists
                // would otherwise catch them before the player does.
                .allowsHitTesting(app.player == nil)
                .disabled(app.player != nil)
                .opacity(app.player == nil ? 1 : 0)
                .accessibilityHidden(app.player != nil)
                #endif
            }
        }
        .background(Theme.background)
        .background { if app.provider != nil { ArtKeeper() } }
        // The sidebar hidden in the browse layout, docked otherwise.
        .onGeometryChange(for: Bool.self) { Device.browseLayout($0.size) } action: { browse = $0; columns = $0 ? .detailOnly : .all }
        .environment(\.browseLayout, browse)
        #if os(iOS)
        // Folding or unfolding an iPhone changes the width: portrait-only, or free to turn.
        .onChange(of: compact) { Device.screenChanged() }
        .fullScreenCover(item: $app.player) { request in
            PlayerView(request: request).environment(app)
        }
        #else
        // On a Mac the player fills the window, title bar and all, and can go full screen (F, or double-click).
        .toolbar(app.player == nil ? .automatic : .hidden, for: .windowToolbar)
        .overlay {
            if let request = app.player {
                PlayerView(request: request).environment(app).id(request.id).ignoresSafeArea()
            }
        }
        #endif
        .alert(joinTitle, isPresented: Binding(get: { joinAsked != nil }, set: { if !$0 { app.scannedCode = nil } })) {
            Button("Join") {
                // Taken now: closing the alert clears the scanned code before the task runs.
                guard let code = joinAsked else { return }
                Task {
                    do { try await app.joinHousehold(code) } catch { linkError = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) { app.scannedCode = nil }
        } message: {
            // Whoever showed the code would see what's watched here: only a device of the person's own.
            Text((app.sync == nil
                  ? "This \(Device.name) will pick up where you left off on your other devices: progress, Continue watching and My List, end-to-end encrypted."
                  : "This \(Device.name) leaves the household it's in now.")
                 + " Only join if one of your own devices is showing this code.")
        }
        .sheet(item: Binding(get: { if case let .addDevice(j) = app.scannedCode { return j } else { return nil } },
                             set: { if $0 == nil { app.scannedCode = nil } }), onDismiss: joinClosed) { join in
            JoinSheet(join: join) { outcome in
                joinOutcome = outcome
                if case .plusNeeded = outcome { app.addAfterPlus = (join, Date()) }
            }
            .environment(app)
        }
        .alert(addedTitle, isPresented: Binding(get: { added != nil }, set: { if !$0 { added = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(added ?? "") }
        .alert("Couldn't add it", isPresented: Binding(get: { linkError != nil }, set: { if !$0 { linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(linkError ?? "") }
        .sheet(item: Binding(get: { Plus.shared.offered }, set: { Plus.shared.offered = $0 }), onDismiss: {
            // Closed without buying: a code that was waiting for telly Plus is let go.
            if !Plus.shared.unlocked { app.joinAfterPlus = nil; app.addAfterPlus = nil }
        }) { PlusOfferView(reason: $0) }
        // telly Plus starting (bought, restored, renewed, or the household's): a linked device
        // catches up straight away.
        .onChange(of: Plus.shared.unlocked) { _, on in if on { Task { await app.syncNow(force: true) } } }
        .alert("Keep your link code in iCloud Keychain?", isPresented: Binding(get: { app.askAboutICloud && !app.plusTurnedOn }, set: { if !$0 { app.askAboutICloud = false } })) {
            Button("Keep in iCloud Keychain") { app.keepCodeInICloud(true) }
            Button("Not now", role: .cancel) { app.notNowForICloud() }
        } message: {
            Text("Your other iPhones and iPads on this Apple Account will join your household by themselves. iCloud Keychain is end-to-end encrypted: telly and its relay never see it. You can change this in Settings → telly Plus.")
        }
        .alert("telly Plus is on", isPresented: $app.plusTurnedOn) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(Plus.shared.onUntil.map { "For this household until \($0.formatted(date: .abbreviated, time: .omitted))." } ?? "For this household.")
        }
    }

    /** The scanned code that asks to join a household, if that's what's waiting. */
    private var joinAsked: ScannedCode? {
        switch app.scannedCode {
        case .joinHousehold?, .link?: return app.scannedCode
        default: return nil
        }
    }

    private var joinTitle: String {
        if case .joinHousehold? = joinAsked { return "Join this TV's household?" }
        return "Join this household?"
    }

    private var addedTitle: String { added == Self.sentMessage ? "Sent" : "Added to your household" }
    private static let sentMessage = "Check the details on your TV and connect."

    private func joinClosed() {
        switch joinOutcome {
        case let .added(sent)?:
            added = sent ? "It picks up where you left off. Check the provider's details on your TV and connect."
                         : "It picks up where you left off once it's signed in to your provider."
        case .sent?: added = Self.sentMessage
        // Adding needs a household, which is telly Plus: the sheet comes back once it's on.
        case .plusNeeded?: Plus.shared.offered = .addTV
        case nil: break
        }
        joinOutcome = nil
    }

    /** Which provider is in use, and a quick switch to another. */
    private var providerSwitcher: some View {
        Menu {
            ForEach(app.providers) { saved in
                Button { Task { await app.switchProvider(saved.id) } } label: {
                    if saved.id == app.activeId { Label(saved.provider.name, systemImage: "checkmark") } else { Text(saved.provider.name) }
                }
            }
            Divider()
            Button("Manage providers…") { app.page = .settings }
        } label: {
            Label(app.provider?.name ?? "Provider", systemImage: "antenna.radiowaves.left.and.right")
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .disabled(app.player != nil)
    }

    /** Films and Series only for Xtream providers; M3U playlists are live channels only. */
    private var sections: [Page] {
        // Films and series (and so downloads) only come from Xtream providers.
        let pages = app.downloadsShown ? Page.allCases : Page.allCases.filter { $0 != .downloads }
        return app.provider?.isXtream == true ? pages : pages.filter { $0 != .films && $0 != .series && $0 != .downloads }
    }

    @ViewBuilder private func page(_ s: Page) -> some View {
        switch s {
        case .home: HomeView()
        case .search: SearchView()
        case .live: LiveView()
        case .films: FilmsView()
        case .series: SeriesListView()
        case .myList: MyListView()
        case .downloads: DownloadsView()
        case .settings: SettingsView()
        }
    }
}

/**
 * Every iPhone, opened out or not, and an iPad in a narrow Split View: a tab bar instead of the
 * sidebar (on a folding iPhone opened out, a sidebar left too little room beside a page), five
 * tabs on every iOS: Live TV, Films and Series share Browse, My List and Downloads share Library.
 */
private struct PhoneTabs: View {
    @Environment(AppModel.self) private var app
    @State private var tab: Tab = .home
    /** Library's page, here so Home's Downloads icon can open it there. */
    @SceneStorage("library") private var library: Page = .myList

    enum Tab: String, Hashable { case home, browse, library, search, settings }

    var body: some View {
        TabView(selection: $tab) {
            stack { home }
                .environment(\.showDownloads, ShowDownloads { library = .downloads; tab = .library })
                .tabItem { Label("Home", systemImage: "house") }.tag(Tab.home)
            stack { BrowseView().refreshInBar() }
                .tabItem { Label("Browse", systemImage: "tv") }.tag(Tab.browse)
            stack { LibraryView(choice: $library).refreshInBar() }
                .tabItem { Label("Library", systemImage: "heart") }.tag(Tab.library)
            stack { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
            stack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        // Switching or adding a provider goes back to Home, as the sidebar does.
        .onChange(of: app.page) { _, page in
            if page == .home { tab = .home } else if page == .settings { tab = .settings }
        }
        #if DEBUG
        .onAppear { if let t = DevHooks.env["TELLY_DEV_TAB"].flatMap(Tab.init) { tab = t } }
        #endif
    }

    /** Home with no bar: Refresh and Downloads float over its top right instead. */
    @ViewBuilder private var home: some View {
        let page = HomeView(shortcuts: true).hiddenBar()
        #if DEBUG
        page.devOpen()
        #else
        page
        #endif
    }

    private func stack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content()
                .scrollContentBackground(.hidden)
                .background(Theme.background.ignoresSafeArea())
        }
    }
}

extension EnvironmentValues {
    /** Opens Downloads where it lives at a narrow width: in Library (for Home's Downloads icon). */
    @Entry var showDownloads: ShowDownloads? = nil
}

/** Wrapped, as @Entry asks of a closure. Its one reader is Home's Downloads button, so a redraw costs little either way. */
struct ShowDownloads {
    let action: () -> Void
    func callAsFunction() { action() }
}

/** A tab's pages switched at the top, as one control in the bar; a single page shows on its own. */
private struct Switched<Choice: Hashable, Page: View>: View {
    let label: String
    let choices: [(Choice, String)]
    @Binding var choice: Choice
    @ViewBuilder let page: (Choice) -> Page

    var body: some View {
        // A choice that's gone (a playlist provider has no films) falls back to the first.
        let shown = choices.contains { $0.0 == choice } ? choice : choices[0].0
        // The switcher stands in for the page's title, so no large title repeats it below.
        page(shown)
            .inlineTitle()
            .toolbar {
                if choices.count > 1 {
                    ToolbarItem(placement: .principal) {
                        Picker(label, selection: $choice) {
                            ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
            }
    }
}

/** Live TV, films and series in one tab at a narrow width. Films and series come only from Xtream providers. */
struct BrowseView: View {
    @Environment(AppModel.self) private var app
    /** The last one chosen, Live TV at first: what most people watch most. */
    @SceneStorage("browse") private var choice: Page = .live

    var body: some View {
        let choices: [(Page, String)] = app.provider?.isXtream == true
            ? [(.live, "Live TV"), (.films, "Films"), (.series, "Series")] : [(.live, "Live TV")]
        Switched(label: "Browse", choices: choices, choice: $choice) { page in
            switch page {
            case .films: FilmsView()
            case .series: SeriesListView()
            default: LiveView()
            }
        }
    }
}

/** My List and Downloads in one tab at a narrow width. Downloads only come from Xtream providers. */
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Binding var choice: Page

    var body: some View {
        let choices: [(Page, String)] = app.downloadsShown
            ? [(.myList, "My List"), (.downloads, "Downloads")] : [(.myList, "My List")]
        Switched(label: "Library", choices: choices, choice: $choice) { page in
            if page == .downloads { DownloadsView() } else { MyListView() }
        }
    }
}

/** A full-page message for empty or failed loads. */
struct Message: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            if let detail { Text(detail).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 460) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
