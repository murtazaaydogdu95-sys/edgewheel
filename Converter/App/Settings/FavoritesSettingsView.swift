import ConverterCore
import SwiftUI

/// Something the Favorites ring can hold: a conversion, a tool or a file action.
struct FavoriteChoice: Identifiable {
    let id: String
    let name: String
    let kind: String

    init(_ converter: any Converter) {
        let entity = ConversionEntity(converter)
        id = entity.id
        name = entity.name
        kind = entity.kind ?? "Video and audio"
    }

    init(_ action: FileAction) {
        id = action.id
        name = action.group.map { "\($0) › \(action.title)" } ?? action.title
        kind = "File actions"
    }

    /// Everything that can be chosen, by kind, in the wheel's order.
    static func all(in registry: ConverterRegistry) -> [(kind: String, choices: [FavoriteChoice])] {
        var groups: [(kind: String, choices: [FavoriteChoice])] = []
        for choice in registry.available.map(FavoriteChoice.init) + FileAction.all.map(FavoriteChoice.init) {
            if let index = groups.firstIndex(where: { $0.kind == choice.kind }) {
                groups[index].choices.append(choice)
            } else {
                groups.append((choice.kind, [choice]))
            }
        }
        return groups
    }
}

/// The Favorites tab of the settings window.
struct FavoritesSettingsView: View {
    @ObservedObject var settings: AppSettings
    let registry: ConverterRegistry

    var body: some View {
        let groups = FavoriteChoice.all(in: registry)
        let known = Dictionary(groups.flatMap(\.choices).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        Form {
            Section {
                ForEach(Array(settings.favorites.enumerated()), id: \.element) { index, id in
                    row(index: index, id: id, choice: known[id])
                }
                Menu("Add Favorite") {
                    ForEach(groups, id: \.kind) { group in
                        Menu(group.kind) {
                            ForEach(group.choices) { choice in
                                Button(choice.name) { settings.addFavorite(choice.id) }
                                    .disabled(settings.favorites.contains(choice.id))
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(settings.favorites.count >= AppSettings.maximumFavorites)
            } header: {
                Text("Favorites ring")
            } footer: {
                Text("The wheel's fourth ring shows the favorites that work for your files, after a slice that repeats what you did last. Scroll once from Convert to reach it, or give it a key under General. Up to \(AppSettings.maximumFavorites) favorites.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func row(index: Int, id: String, choice: FavoriteChoice?) -> some View {
        HStack {
            Text(choice?.name ?? "Not available on this Mac")
            Text(choice?.kind ?? "").foregroundStyle(.secondary)
            Spacer()
            Group {
                Button { settings.moveFavorite(at: index, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).accessibilityLabel("Move up")
                Button { settings.moveFavorite(at: index, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == settings.favorites.count - 1).accessibilityLabel("Move down")
                Button { settings.removeFavorite(id) } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel("Remove")
            }
            .buttonStyle(.borderless)
        }
    }
}
