import SwiftUI

/** One choice in the category picker: its tag (what the page selects by), name and count. */
struct CategoryOption: Identifiable {
    let id: String
    let name: String
    var count: Int?
    var icon: String?
    /** What's in it, for a category that can be starred; nil for Favourites and All. */
    var kind: FavKind?
}

extension AppModel {
    /** Favourites and All first, then the starred categories, then the rest in the provider's order. */
    func starredFirst(_ options: [CategoryOption]) -> [CategoryOption] {
        func starred(_ o: CategoryOption) -> Bool { o.kind.map { isStarred($0, o.name) } ?? false }
        return options.filter { $0.kind == nil } + options.filter(starred) + options.filter { $0.kind != nil && !starred($0) }
    }
}

/**
 * On an iPhone, and an iPad held upright (see browseLayout), the categories in place of their
 * column: a bar that always says which one is showing, and opens the list with a box to type and
 * narrow it.
 */
struct CategoryBar: View {
    let options: [CategoryOption]
    @Binding var selection: String?
    @State private var choosing = false
    /** A set colour: .secondary on glass takes on the poster behind it, and fades into it. */
    private static let quiet = Color.white.opacity(0.75)

    var body: some View {
        let current = options.first { $0.id == selection }
        Button { choosing = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(Theme.accent)
                Text("Category").foregroundStyle(Self.quiet)
                Text(current?.name ?? "Choose").fontWeight(.semibold).lineLimit(1)
                if let n = current?.count { Text("\(n)").foregroundStyle(Self.quiet).font(.callout) }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.callout.weight(.semibold)).foregroundStyle(Self.quiet)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .barGlass()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Category: \(current?.name ?? "none"). Choose another")
        .sheet(isPresented: $choosing) {
            CategoryList(options: options, selection: $selection) { choosing = false }
                .presentationDetents([.large])
        }
    }
}

extension View {
    /**
     * Keeps a bar above a scrolling page. On iOS 26 the page blurs and darkens as it goes under
     * the bar, and under the search box above it, so bright posters don't drown the words.
     */
    @ViewBuilder func topBar(@ViewBuilder _ bar: () -> some View) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar).scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            safeAreaInset(edge: .top, spacing: 0, content: bar)
        }
        #else
        safeAreaInset(edge: .top, spacing: 0, content: bar)
        #endif
    }

    /** Glass like the search box above it, darkened so it reads over any poster; frosted before iOS 26. */
    @ViewBuilder fileprivate func barGlass() -> some View {
        let shaped = contentShape(Capsule())
        #if os(iOS)
        if #available(iOS 26, *) {
            shaped.glassEffect(.regular.tint(Theme.background.opacity(0.7)).interactive(), in: .capsule)
        } else {
            shaped.background(.bar, in: Capsule())
        }
        #else
        shaped.background(.bar, in: Capsule())
        #endif
    }
}

/** Every category with its count, the current one ticked, narrowed as you type. */
private struct CategoryList: View {
    @Environment(AppModel.self) private var app
    let options: [CategoryOption]
    @Binding var selection: String?
    let done: () -> Void
    @State private var query = ""
    /** The order when it opened: a category starred here stays under the finger, and is first next time. */
    @State private var ordered: [CategoryOption]?

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let all = ordered ?? app.starredFirst(options)
        let shown = q.isEmpty ? all : all.filter { $0.name.localizedStandardContains(q) }
        NavigationStack {
            List {
                if q.isEmpty, let kind = options.last?.kind { StarHint(kind: kind).listRowSeparator(.hidden, edges: .top) }
                ForEach(shown) { o in
                    HStack(spacing: 4) {
                        Button { selection = o.id; done() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent).opacity(o.id == selection ? 1 : 0)
                                if let icon = o.icon { Image(systemName: icon).foregroundStyle(.yellow) }
                                Text(o.name).lineLimit(2)
                                Spacer(minLength: 8)
                                if let n = o.count { Text("\(n)").foregroundStyle(Theme.faint).font(.caption) }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(o.id == selection ? .isSelected : [])
                        if let kind = o.kind { CategoryStar(kind: kind, name: o.name) } else { Color.clear.frame(width: 44, height: 44) }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                }
            }
            .listStyle(.plain)
            .overlay { if shown.isEmpty { Message(title: "No category called \u{201C}\(q)\u{201D}") } }
            .filterField($query, prompt: "Find a category")
            .navigationTitle("Categories")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: done) } }
        }
        .onAppear { ordered = app.starredFirst(options) }
    }
}

/** What a star does, above the categories. */
private struct StarHint: View {
    let kind: FavKind

    var body: some View {
        Text(kind == .live ? "Star the categories you use, and they come first here."
             : "Star the categories you use. They come first here, and Home shows what\u{2019}s new in them.")
            .font(.footnote).foregroundStyle(Theme.muted)
    }
}

/** Stars a category, or takes its star away. */
private struct CategoryStar: View {
    @Environment(AppModel.self) private var app
    let kind: FavKind
    let name: String

    var body: some View {
        let on = app.isStarred(kind, name)
        Button { withAnimation { app.toggleStar(kind, name) }; lightTap() } label: {
            Image(systemName: on ? "star.fill" : "star").contentTransition(.symbolEffect(.replace)).foregroundStyle(on ? Color.yellow : Theme.faint)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(on ? "Remove star from \(name)" : "Star \(name)")
    }
}

/** The categories in a column beside what's in them, where there's room: on the page's slate, the chosen one in the accent's soft fill. */
struct CategoryColumn: View {
    @Environment(AppModel.self) private var app
    let options: [CategoryOption]
    @Binding var selection: String?
    let width: CGFloat

    var body: some View {
        List(selection: $selection) {
            ForEach(app.starredFirst(options)) { o in
                HStack(spacing: 6) {
                    if let icon = o.icon { Image(systemName: icon).foregroundStyle(.yellow) }
                    Text(o.name).lineLimit(1)
                    Spacer(minLength: 4)
                    if let n = o.count { Text("\(n)").foregroundStyle(Theme.faint).font(.caption) }
                    if let kind = o.kind { CategoryStar(kind: kind, name: o.name) }
                }
                .tag(o.id)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: o.kind == nil ? 16 : 6))
                .listRowBackground((selection == o.id ? Theme.accent.opacity(0.16) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 6))
            }
        }
        .listStyle(.plain)
        // On the page's slate, not the system's black.
        .scrollContentBackground(.hidden)
        .frame(width: width)
    }
}
