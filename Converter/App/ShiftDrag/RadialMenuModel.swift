import ConverterCore
import Foundation

/// What the wheel shows for the files being dragged, and what the cursor is
/// over. It has four rings: formats to convert to, file tools, file actions,
/// and the user's favorites from all of those. The first two come from
/// `ConversionMenuModel`, so they match the menu bar picker.
@MainActor
final class RadialMenuModel: ObservableObject {
    enum Phase: Equatable {
        /// Shown, but the drag hasn't entered the panel yet, so the files
        /// aren't known.
        case waiting
        case ready
        case unavailable(String)
    }

    /// What a drop on a slice does.
    enum Target {
        case convert(any Converter)
        case action(FileAction)

        var id: String {
            switch self {
            case .convert(let converter): return converter.id
            case .action(let action): return action.id
            }
        }

        var title: String {
            switch self {
            case .convert(let converter): return converter.title
            case .action(let action): return action.title
            }
        }

        /// The title with its group, for a slice outside that group: "Resize 1920 px".
        var fullTitle: String {
            switch self {
            case .convert(let converter): return converter.menuGroup.map { "\($0) \(converter.title)" } ?? converter.title
            case .action(let action): return action.group.map { "\($0) \(action.title)" } ?? action.title
            }
        }
    }

    struct Slice: Identifiable {
        let id: Int
        let title: String
        let symbol: String?
        /// Set for a single conversion.
        var converter: (any Converter)?
        /// Set for a file action.
        var action: FileAction?
        /// Members of a group ("More Formats", "Resize", "Share"); empty otherwise.
        var members: [Target] = []

        var isGroup: Bool { converter == nil && action == nil }
    }

    let geometry: RadialGeometry
    let registry: ConverterRegistry
    /// Converter ids the user put first (read each time the ring fills).
    let preferred: () -> [String]
    /// Which key opens which ring, for the hint in the middle.
    var ringKeys: () -> RingKeys = { .standard }
    /// Ids of the favorites, in order (read each time the ring fills).
    var favorites: () -> [String] = { [] }
    /// Id of what was last done with the wheel or the menu.
    var lastUsed: () -> String? = { nil }
    /// The file actions that work for the dragged files on this Mac.
    var availableActions: ([URL]) -> [FileAction] = { FileAction.available(for: $0) }
    /// Drives the appear and disappear animation.
    @Published var isPresented = false
    @Published private(set) var phase: Phase = .waiting
    @Published private(set) var mode: RingMode = .formats
    @Published private(set) var hit: RadialGeometry.Hit = .outside
    /// Index of the group slice whose sub-ring is open.
    @Published private(set) var openGroup: Int?
    private(set) var inputs: [InputFile] = []
    private var rings: [RingMode: [Slice]] = [:]

    init(geometry: RadialGeometry = RadialGeometry(), registry: ConverterRegistry = .standard,
         preferred: @escaping () -> [String] = { [] }) {
        self.geometry = geometry
        self.registry = registry
        self.preferred = preferred
    }

    /// The slices of the ring on show.
    var slices: [Slice] { rings[mode] ?? [] }

    func reset(mode: RingMode = .formats) {
        phase = .waiting
        rings = [:]
        inputs = []
        self.mode = mode
        hit = .outside
        openGroup = nil
    }

    /// Shows another ring; keeps the loaded files.
    func setMode(_ mode: RingMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        hit = .outside
        openGroup = nil
    }

    /// Fills all four rings for the dragged files.
    func load(_ urls: [URL]) {
        let inputs = urls.compactMap { try? InputFile(url: $0) }
        self.inputs = inputs
        hit = .outside
        openGroup = nil
        guard !inputs.isEmpty else {
            rings = [:]
            phase = .unavailable("Nothing to work with")
            return
        }
        let converters = registry.converters(for: inputs)
        let actions = availableActions(inputs.map(\.url))
        let menu = ConversionMenuModel(converters: converters, preferred: preferred())
        rings[.formats] = Self.slices(from: menu.formats)
        rings[.tools] = Self.slices(from: menu.tools)
        rings[.actions] = Self.slices(from: actions)
        rings[.favorites] = favoriteSlices(converters: converters, actions: actions)
        phase = .ready
    }

    /// "Repeat" first, then the favorites that work for these files.
    private func favoriteSlices(converters: [any Converter], actions: [FileAction]) -> [Slice] {
        func slice(_ id: String, repeats: Bool) -> Slice? {
            if let converter = converters.first(where: { $0.id == id }) {
                let title = Target.convert(converter).fullTitle
                return Slice(id: 0, title: repeats ? "Repeat \(title)" : title,
                             symbol: repeats ? "repeat" : Self.symbol(for: converter) ?? converter.menuGroup.flatMap(Self.symbol(forGroup:)),
                             converter: converter)
            }
            return actions.first { $0.id == id }.map { action in
                let title = Target.action(action).fullTitle
                return Slice(id: 0, title: repeats ? "Repeat \(title)" : title, symbol: repeats ? "repeat" : action.symbol, action: action)
            }
        }
        let slices = [lastUsed().flatMap { slice($0, repeats: true) }] + favorites().map { slice($0, repeats: false) }
        return slices.compactMap { $0 }.enumerated().map { index, slice in
            Slice(id: index, title: slice.title, symbol: slice.symbol, converter: slice.converter, action: slice.action)
        }
    }

    private static func slices(from entries: [ConversionMenuModel.Entry]) -> [Slice] {
        entries.enumerated().map { index, entry in
            switch entry {
            case .converter(let converter):
                return Slice(id: index, title: converter.title, symbol: symbol(for: converter), converter: converter)
            case .group(let title, let members):
                // Slices are narrow: the menu bar's "More Formats" is just "More" here.
                let short = title == ConversionMenuModel.moreFormatsTitle ? "More" : title
                return Slice(id: index, title: short, symbol: symbol(forGroup: title), members: members.map(Target.convert))
            }
        }
    }

    /// One slice per action, with grouped actions ("Share") in a sub-ring.
    private static func slices(from actions: [FileAction]) -> [Slice] {
        var slices: [Slice] = []
        for action in actions {
            guard let group = action.group else {
                slices.append(Slice(id: slices.count, title: action.title, symbol: action.symbol, action: action))
                continue
            }
            if let index = slices.firstIndex(where: { $0.isGroup && $0.title == group }) {
                slices[index].members.append(.action(action))
            } else {
                slices.append(Slice(id: slices.count, title: group, symbol: symbol(forGroup: group), members: [.action(action)]))
            }
        }
        return slices
    }

    var openGroupMembers: [Target] {
        openGroup.map { slices[$0].members } ?? []
    }

    /// Updates what's under the cursor (y-up point relative to the centre).
    /// Returns the group slice to open after a short dwell, if the cursor
    /// just moved onto one.
    @discardableResult
    func hover(at point: CGPoint) -> Int? {
        let open = openGroup.map { (parent: $0, members: slices[$0].members.count) }
        let newHit = geometry.hit(point, count: phase == .ready ? slices.count : 0, openGroup: open)
        defer { hit = newHit }
        switch newHit {
        case .slice(let index):
            if index != openGroup { openGroup = nil }
            return slices[index].isGroup && index != openGroup && newHit != hit ? index : nil
        case .center:
            openGroup = nil
            return nil
        case .subSlice, .outside:
            return nil
        }
    }

    func openGroup(_ index: Int) {
        guard slices.indices.contains(index), slices[index].isGroup, hit == .slice(index) else { return }
        openGroup = index
    }

    // MARK: Choosing with clicks and keys

    enum Choice {
        case pick(Target)
        /// The group under the pointer opened its sub-ring.
        case openedGroup
        case cancel
    }

    /// What a click, or Enter, on the current selection does.
    func choose() -> Choice {
        if let target { return .pick(target) }
        if case .slice(let index) = hit, slices.indices.contains(index), slices[index].isGroup {
            openGroup(index)
            return .openedGroup
        }
        return .cancel
    }

    /// Moves the selection one slice clockwise (+1) or back (-1), within the
    /// sub-ring when one is open.
    func moveSelection(by step: Int) {
        guard phase == .ready else { return }
        if openGroup != nil, !openGroupMembers.isEmpty {
            let count = openGroupMembers.count
            if case .subSlice(let index) = hit {
                hit = .subSlice((index + step + count) % count)
            } else {
                hit = .subSlice(step > 0 ? 0 : count - 1)
            }
        } else if !slices.isEmpty {
            if case .slice(let index) = hit {
                hit = .slice((index + step + slices.count) % slices.count)
            } else {
                hit = .slice(step > 0 ? 0 : slices.count - 1)
            }
        }
    }

    func clearHover() {
        hit = .outside
    }

    /// What a drop at the current position would do; nil means it cancels.
    var target: Target? {
        switch hit {
        case .slice(let index):
            guard slices.indices.contains(index) else { return nil }
            if let converter = slices[index].converter { return .convert(converter) }
            return slices[index].action.map(Target.action)
        case .subSlice(let index):
            let members = openGroupMembers
            return members.indices.contains(index) ? members[index] : nil
        case .center, .outside:
            return nil
        }
    }

    /// Text for the middle of the ring.
    var caption: (title: String, detail: String?) {
        switch phase {
        case .waiting:
            return (mode.title, nil)
        case .unavailable(let message):
            return (message, nil)
        case .ready:
            if hit == .center { return ("Cancel", nil) }
            if slices.isEmpty { return (emptyMessage, mode == .favorites && favorites().isEmpty ? "Add them in Settings" : "Scroll for more") }
            switch target {
            case .convert(let converter):
                return (converter.title, OutputPreview.name(of: converter, for: inputs) ?? "\(inputs.count) files")
            case .action(let action):
                let title = action == .shareMore ? "Share…" : action.title
                return (title, inputs.count == 1 ? inputs[0].url.lastPathComponent : "\(inputs.count) items")
            case nil:
                if case .slice(let index) = hit, slices[index].isGroup { return (slices[index].title, nil) }
                return (inputs.count == 1 ? inputs[0].url.lastPathComponent : "\(inputs.count) items", nil)
            }
        }
    }

    private var emptyMessage: String {
        switch mode {
        case .formats: return inputs.count == 1 ? "No formats for this" : "No common format"
        case .tools: return inputs.count == 1 ? "No tools for this" : "No common tool"
        case .actions: return "No actions"
        case .favorites: return favorites().isEmpty ? "No favorites yet" : "No favorites for this"
        }
    }

    private static func symbol(for converter: any Converter) -> String? {
        switch converter.id {
        case "image.compress", "video.compress", "audio.compress", "pdf.compress": return "arrow.down.right.and.arrow.up.left"
        case "image.stripMetadata", "video.stripMetadata", "pdf.stripMetadata": return "eye.slash"
        case let id where id.hasPrefix("image.crop."): return "crop"
        case "image.rotate.left": return "rotate.left"
        case "image.rotate.right": return "rotate.right"
        case "image.rotate.180": return "arrow.clockwise"
        case "image.flip.horizontal": return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case "image.flip.vertical": return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        case let id where id.hasPrefix("image.fit."): return "scalemass"
        // A macOS 14 symbol, like the tool itself.
        case "image.removeBackground": return "person.and.background.dotted"
        case "ocr.text": return "text.viewfinder"
        case "media.trim": return "scissors"
        case "video.removeAudio": return "speaker.slash"
        case "pdf.split", "pdf.merge", "image.combinePDF": return "doc.on.doc"
        case "image.pdf", "document.pdf", "sheet.pdf": return "doc"
        case "sheet.xlsx", "sheet.csv": return "tablecells"
        case "archive.extract": return "archivebox"
        case "video.frame": return "camera"
        case let id where id.hasPrefix("image.video."): return "film"
        default: return nil
        }
    }

    private static func symbol(forGroup title: String) -> String? {
        switch title {
        case "Resize": return "arrow.up.left.and.arrow.down.right"
        case "Crop": return "crop"
        case "Rotate": return "rotate.right"
        case "Fit to Size": return "scalemass"
        case FileAction.shareGroup: return "square.and.arrow.up"
        case "Audio": return "waveform"
        case "Archive": return "archivebox"
        default: return "ellipsis"
        }
    }
}
