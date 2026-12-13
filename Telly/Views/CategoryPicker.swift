import SwiftUI

/** One choice in the category picker: its tag (what the page selects by), name and count. */
struct CategoryOption: Identifiable {
    let id: String
    let name: String
    var count: Int?
    var icon: String?
}

/**
 * On an iPad held upright (see browseLayout), the categories in place of their column: a bar
 * that always says which one is showing, and opens the list with a box to type and narrow it.
 */
struct CategoryBar: View {
    let options: [CategoryOption]
    @Binding var selection: String?
    @State private var choosing = false

    var body: some View {
        let current = options.first { $0.id == selection }
        Button { choosing = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(Theme.accent)
                Text("Category").foregroundStyle(Theme.muted)
                Text(current?.name ?? "Choose").fontWeight(.semibold).lineLimit(1)
                if let n = current?.count { Text("\(n)").foregroundStyle(Theme.faint).font(.callout) }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down").font(.callout.weight(.semibold)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Category: \(current?.name ?? "none"). Choose another")
        .sheet(isPresented: $choosing) {
            CategoryList(options: options, selection: $selection) { choosing = false }
                .presentationDetents([.large])
        }
    }
}

/** Every category with its count, the current one ticked, narrowed as you type. */
private struct CategoryList: View {
    let options: [CategoryOption]
    @Binding var selection: String?
    let done: () -> Void
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? options : options.filter { $0.name.localizedStandardContains(q) }
        NavigationStack {
            List(shown) { o in
                Button { selection = o.id; done() } label: {
                    HStack(spacing: 10) {
                        if let icon = o.icon { Image(systemName: icon).foregroundStyle(.yellow) }
                        Text(o.name).lineLimit(1)
                        Spacer()
                        if let n = o.count { Text("\(n)").foregroundStyle(Theme.faint).font(.caption) }
                        Image(systemName: "checkmark").foregroundStyle(Theme.accent).opacity(o.id == selection ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .overlay { if shown.isEmpty { Message(title: "No category called \u{201C}\(q)\u{201D}") } }
            .filterField($query, prompt: "Find a category")
            .navigationTitle("Categories")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: done) } }
        }
    }
}
