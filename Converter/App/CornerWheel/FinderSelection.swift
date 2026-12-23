import AppKit
import Carbon

/// Why the files selected in Finder couldn't be read.
enum FinderSelectionError: Error, Equatable {
    /// The user said no to controlling Finder.
    case notAllowed
    case timedOut
    case failed(Int)
}

/// Whether this app may ask Finder for its selection.
enum AutomationStatus: Equatable, Sendable {
    case allowed, denied
    /// macOS will ask the first time.
    case notAskedYet
    case unknown
}

/// Finder's selection. Swappable for tests.
@MainActor
protocol FinderSelecting: AnyObject {
    var isFinderActive: Bool { get }
    func status() async -> AutomationStatus
    /// Lets macOS ask for permission, if it hasn't yet, and waits for the answer.
    func requestPermission() async -> AutomationStatus
    /// The selected files and folders, on the desktop too.
    func selection() async throws -> [URL]
}

/// Asks Finder with a raw Apple event, off the main thread. No AppleScript
/// text is involved, so no path can be misread because of its characters.
@MainActor
final class FinderSelection: FinderSelecting {
    nonisolated static let finderID = "com.apple.finder"
    nonisolated static let timeout: TimeInterval = 2

    var isFinderActive: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderID }

    func status() async -> AutomationStatus { await Self.permission(asking: false) }
    func requestPermission() async -> AutomationStatus { await Self.permission(asking: true) }

    func selection() async throws -> [URL] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                continuation.resume(with: Result { try Self.readSelection() })
            }
        }
    }

    private nonisolated static func permission(asking: Bool) async -> AutomationStatus {
        await withCheckedContinuation { continuation in
            // Blocks until the user answers when it asks, so never on the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                let finder = NSAppleEventDescriptor(bundleIdentifier: finderID)
                guard let target = finder.aeDesc else { return continuation.resume(returning: .unknown) }
                let result = AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, asking)
                continuation.resume(returning: status(for: result))
            }
        }
    }

    nonisolated static func status(for result: OSStatus) -> AutomationStatus {
        switch Int(result) {
        case Int(noErr): return .allowed
        case errAEEventNotPermitted: return .denied
        case errAEEventWouldRequireUserConsent: return .notAskedYet
        default: return .unknown
        }
    }

    nonisolated static func error(for code: Int) -> FinderSelectionError {
        switch code {
        case errAEEventNotPermitted, errAEEventWouldRequireUserConsent: return .notAllowed
        case errAETimeout: return .timedOut
        default: return .failed(code)
        }
    }

    /// `get selection as alias list`, as an Apple event.
    private nonisolated static func readSelection() throws -> [URL] {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: finderID),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        guard let property = NSAppleEventDescriptor.record().coerce(toDescriptorType: typeAERecord) else {
            throw FinderSelectionError.failed(0)
        }
        let selection: OSType = 0x73656c65 // 'sele'
        property.setDescriptor(NSAppleEventDescriptor(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
        property.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        property.setDescriptor(NSAppleEventDescriptor(typeCode: selection), forKeyword: AEKeyword(keyAEKeyData))
        property.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
        guard let object = property.coerce(toDescriptorType: typeObjectSpecifier) else { throw FinderSelectionError.failed(0) }
        event.setParam(object, forKeyword: keyDirectObject)
        event.setParam(NSAppleEventDescriptor(typeCode: typeAlias), forKeyword: AEKeyword(keyAERequestedType))

        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
        } catch {
            throw Self.error(for: (error as NSError).code)
        }
        if let code = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, code != 0 {
            throw Self.error(for: Int(code))
        }
        return reply.paramDescriptor(forKeyword: keyDirectObject).map(urls(in:)) ?? []
    }

    /// File URLs from a list of aliases, or from a single one.
    nonisolated static func urls(in result: NSAppleEventDescriptor) -> [URL] {
        let items = result.descriptorType == typeAEList
            ? (0..<result.numberOfItems).compactMap { result.atIndex($0 + 1) }
            : [result]
        return items.compactMap { item in
            item.coerce(toDescriptorType: typeFileURL).flatMap { URL(dataRepresentation: $0.data, relativeTo: nil) }
        }
    }
}
