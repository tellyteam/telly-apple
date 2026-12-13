import SwiftUI

/**
 * Categories on the left, their channels on the right; tap a channel to watch. On an iPad held
 * upright, the categories are a bar above the channels instead (CategoryBar).
 */
struct LiveView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.compactWidth) private var compact
    /** An iPad held upright (see browseLayout): the categories are a bar above the channels. */
    @Environment(\.browseLayout) private var browse
    /**
     * An iPhone's page too narrow for a column of categories beside the list: they're a menu
     * instead. (An iPad goes by browseLayout, measured on the window, not this page.)
     */
    @State private var narrow = false
    /** The page's width, so the categories take a share of it rather than a fixed 300. */
    @State private var width: CGFloat = 1000
    /** The chosen category, kept for the window (and when the page is remade). */
    @SceneStorage("category.live") private var group: String?
    @State private var filter = ""
    /** What the filter matched, worked out off the main thread; nil while there's no filter. */
    @State private var matches: [Channel]?

    var body: some View {
        let groups = app.live ?? []
        HStack(spacing: 0) {
            // At a narrow width the categories are a menu in the bar instead.
            if !(compact || narrow || browse) { categories(groups); Divider() }
            let channels = matches ?? inGroup
            VStack(spacing: 0) {
            if browse, app.live != nil {
                CategoryBar(options: options(groups), selection: $group).padding(.horizontal, 20).padding(.vertical, 8)
            }
            if app.live == nil {
                Message(title: app.refreshing ? "Loading channels…" : "No channels yet", detail: app.loadError)
            } else if group == Self.favourites && channels.isEmpty && filter.isEmpty {
                Message(title: "No favourite channels yet", detail: Self.howToFavourite)
            } else {
                List(channels) { c in
                    Button { app.playChannel(c, in: group == Self.favourites ? channels : nil) } label: { ChannelRow(channel: c) }
                        .swipeActions { favouriteSwipe(c) }
                        .contextMenu { favouriteSwipe(c) }
                        // On the page's dark slate, not black rows that make the bars look like blocks over them.
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .filterField($filter, prompt: "Filter channels")
            }
            }
        }
        .navigationTitle(group == Self.favourites ? "Favourites" : group == Self.all ? "All channels" : group ?? "Live TV")
        .inlineTitle()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; narrow = $0 < 720 && Device.phone }
        .toolbar { if (compact || narrow) && !browse, !groups.isEmpty { ToolbarItem(placement: .primaryAction) { groupMenu(groups) } } }
        // All, so the filter searches every channel from the start.
        .onAppear { if group == nil { group = Self.all } }
        .task(id: FilterKey(text: filter, group: group, list: app.liveCatalogue?.version, favourites: app.favourites.count)) { await runFilter() }
    }

    private struct FilterKey: Equatable { let text: String; let group: String?; let list: UUID?; let favourites: Int }

    /** After a short pause in typing, so each key press doesn't search every channel. */
    private func runFilter() async {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let catalogue = app.liveCatalogue else { matches = nil; return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let items: [Channel]? = group == Self.all ? nil : inGroup
        let found = await Task.detached(priority: .userInitiated) { catalogue.filter(q, in: items) }.value
        if !Task.isCancelled { matches = found }
    }

    private func options(_ groups: [ItemGroup<Channel>]) -> [CategoryOption] {
        // Favourites always first, even when empty (PLAYBACK.md, Lists).
        [CategoryOption(id: Self.favourites, name: "Favourites", icon: "star.fill")]
            + (groups.isEmpty ? [] : [CategoryOption(id: Self.all, name: "All channels", count: app.liveCatalogue?.all.count)])
            + groups.map { CategoryOption(id: $0.name, name: $0.name, count: $0.items.count) }
    }

    private func categoryPicker(_ groups: [ItemGroup<Channel>]) -> some View {
        Picker("Category", selection: $group) {
            // Always first, even when empty (PLAYBACK.md, Lists).
            Label("Favourites", systemImage: "star.fill").tag(Optional(Self.favourites))
            if !groups.isEmpty { Text("All channels").tag(Optional(Self.all)) }
            ForEach(groups) { g in Text(g.name).tag(Optional(g.name)) }
        }
    }

    private func groupMenu(_ groups: [ItemGroup<Channel>]) -> some View {
        Menu {
            categoryPicker(groups)
        } label: {
            Label("Categories", systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private func categories(_ groups: [ItemGroup<Channel>]) -> some View {
            List(selection: $group) {
                // Always first, even when empty (PLAYBACK.md, Lists).
                Label("Favourites", systemImage: "star.fill").tag(Self.favourites)
                    .listRowBackground(rowBackground(Self.favourites))
                if !groups.isEmpty {
                    HStack { Text("All channels"); Spacer(); Text("\(app.liveCatalogue?.all.count ?? 0)").foregroundStyle(Theme.faint).font(.caption) }
                        .tag(Self.all)
                        .listRowBackground(rowBackground(Self.all))
                }
                ForEach(groups) { g in
                    HStack { Text(g.name).lineLimit(1); Spacer(); Text("\(g.items.count)").foregroundStyle(Theme.faint).font(.caption) }
                        .tag(g.name)
                        .listRowBackground(rowBackground(g.name))
                }
            }
            .listStyle(.plain)
            // On the page's slate like the channels, not the system's black.
            .scrollContentBackground(.hidden)
            // A share of the page, so the channels keep room for their names beside the sidebar.
            .frame(width: min(300, max(200, width * 0.32)))
    }

    /** The chosen category in the accent's soft fill, the rest clear on the slate. */
    private func rowBackground(_ tag: String) -> some View {
        (group == tag ? Theme.accent.opacity(0.16) : Color.clear).clipShape(RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 6)
    }

    private static let favourites = "\u{1}favourites"
    #if os(macOS)
    private static let howToFavourite = "Right-click a channel and choose Favourite."
    #else
    private static let howToFavourite = "Swipe left on a channel, or touch and hold it, and choose Favourite."
    #endif
    private static let all = "\u{1}all"

    /** The chosen category: Favourites, every channel once (prepared with the list), or one category. */
    private var inGroup: [Channel] {
        group == Self.favourites ? app.favouriteItems().live
            : group == Self.all ? app.liveCatalogue?.all ?? []
            : app.live?.first { $0.name == group }?.items ?? []
    }

    @ViewBuilder private func favouriteSwipe(_ c: Channel) -> some View {
        let on = app.isFavourite(.live, c.id)
        Button { app.toggleFavourite(.live, c.id) } label: { Label(on ? "Unfavourite" : "Favourite", systemImage: on ? "star.slash" : "star") }
            .tint(.yellow)
    }
}

struct ChannelRow: View {
    @Environment(AppModel.self) private var app
    let channel: Channel
    var body: some View {
        HStack(spacing: 14) {
            Artwork(url: channel.logo, title: "", contentMode: .fit)
                .frame(width: 64, height: 40)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(channel.name).lineLimit(1)
            Spacer()
            if app.isFavourite(.live, channel.id) { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
        }
        .contentShape(Rectangle())
    }
}
