import SwiftUI

/// «Мои места» — behind the button at the right of the search: home, work, the favourites under the owner's names and
/// the recent destinations. A tap builds the route; swiping a row renames it, makes it a favourite or removes it.
struct PlacesSheet: View {
    @Bindable var nav: Navigator
    var done: () -> Void
    @State private var renaming: NavPlace?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Дом и работа") {
                    own("Дом", "house.fill", nav.places.home)
                    own("Работа", "briefcase.fill", nav.places.work)
                }
                Section("Избранное") {
                    if nav.places.favorites.isEmpty {
                        Text("удерживай точку на карте и нажми «Избранное»").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(nav.places.favorites) { p in
                        row(p, icon: "star.fill")
                            .swipeActions(edge: .trailing) {
                                Button("Убрать", role: .destructive) { nav.places.removeFavorite(p) }
                                Button("Имя") { name = p.title; renaming = p }.tint(Palette.session)
                            }
                    }
                }
                let recent = nav.places.recents.filter { !nav.places.isFavorite($0) }
                if !recent.isEmpty {
                    Section("Недавние") {
                        ForEach(recent) { p in
                            row(p, icon: "clock.arrow.circlepath")
                                .swipeActions(edge: .trailing) {
                                    Button("Забыть", role: .destructive) { nav.places.forget(p) }
                                    Button("★") { name = p.title; renaming = p; favoriteOnSave = true }.tint(Palette.llm)
                                }
                        }
                    }
                }
            }
            .navigationTitle("Мои места")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово", action: done) } }
            .alert("Название места", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil; favoriteOnSave = false } })) {
                TextField("например, Мастерская", text: $name)
                Button("Сохранить") {
                    if let p = renaming {
                        if favoriteOnSave { nav.places.addFavorite(p, name: name) } else { nav.places.rename(p, to: name) }
                    }
                    renaming = nil; favoriteOnSave = false
                }
                Button("Отмена", role: .cancel) { renaming = nil; favoriteOnSave = false }
            }
        }
    }

    @State private var favoriteOnSave = false

    private func own(_ title: String, _ icon: String, _ place: NavPlace?) -> some View {
        Group {
            if let place {
                row(place, icon: icon, label: title)
                    .swipeActions(edge: .trailing) { Button("Имя") { name = place.title; renaming = place }.tint(Palette.session) }
            } else {
                Label("\(title) — удерживай точку на карте", systemImage: icon).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ p: NavPlace, icon: String, label: String? = nil) -> some View {
        Button {
            done()
            nav.route(to: p)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Palette.vera).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label.map { "\($0) · \(p.title)" } ?? p.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                    if let s = p.subtitle { Text(s).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .frame(minHeight: 44)
        }
    }
}
