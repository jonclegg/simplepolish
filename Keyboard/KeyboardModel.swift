import Observation
import UIKit

/// What the keyboard's buttons do: Record hands off to the app, Polish cleans
/// the whole text field with S1-mini, and Undo takes back whichever of those
/// last changed the text.
@MainActor
@Observable
final class KeyboardModel {
    enum Notice: Equatable {
        case polishing
        case message(String)
    }

    /// The last change this keyboard made, so Undo can take it back.
    private enum Change {
        case polish(original: String, polished: String)
        case insertion(String)

        /// The text this change left just before the cursor.
        var written: String {
            switch self {
            case .polish(_, let polished): polished
            case .insertion(let text): text
            }
        }
    }

    private(set) var notice: Notice?
    private(set) var showsNextKeyboard = false
    private var lastChange: Change?
    @ObservationIgnored private var polishTask: Task<Void, Never>?
    var canUndo: Bool { lastChange != nil && notice != .polishing }

    @ObservationIgnored private unowned let controller: KeyboardViewController
    private var proxy: UITextDocumentProxy { controller.textDocumentProxy }

    private static let fullAccessMessage = "Turn on Allow Full Access for SimplePolish in Settings > General > Keyboard > Keyboards."

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    func refresh() {
        showsNextKeyboard = controller.needsInputModeSwitchKey
    }

    func nextKeyboard() {
        controller.advanceToNextInputMode()
    }

    // MARK: - Record

    func record() {
        guard controller.hasFullAccess else { return notice = .message(Self.fullAccessMessage) }
        guard notice != .polishing else { return }
        notice = controller.openContainingApp(AppGroup.recordURL)
            ? nil
            : .message("Couldn't open SimplePolish. Open it from the Home Screen to record.")
    }

    /// Types what the app made from a recording, if it's waiting.
    func insertPendingText() {
        guard controller.hasFullAccess, notice != .polishing, let text = AppGroup.PendingText.take() else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        let needsSpace = before.last.map { !$0.isWhitespace } ?? false
        let inserted = needsSpace ? " " + text : text
        proxy.insertText(inserted)
        lastChange = .insertion(inserted)
        notice = nil
    }

    // MARK: - Polish

    func polish() {
        guard controller.hasFullAccess else { return notice = .message(Self.fullAccessMessage) }
        guard notice != .polishing else { return }
        notice = .polishing
        let document = proxy.documentIdentifier
        polishTask = Task {
            do {
                let reader = DocumentReader(proxy: proxy)
                let text = try await reader.readWholeDocument()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    notice = .message("Type some text first, then Polish cleans it up.")
                    return
                }
                let polished = try await S1Mini.clean(text, onGPU: true)
                // Replacing deletes backward from the cursor, so it must still be the field that was read.
                try Task.checkCancellation()
                guard proxy.documentIdentifier == document else { throw DocumentReaderError.textChanged }
                // The reader left the cursor at the end of the field.
                try reader.replace(text, with: polished)
                lastChange = .polish(original: text, polished: polished)
                notice = nil
            } catch is CancellationError {
                notice = nil
            } catch {
                notice = .message(error.localizedDescription)
            }
        }
    }

    // MARK: - Undo

    func undo() {
        guard let change = lastChange, notice != .polishing else { return }
        lastChange = nil
        // The host shares only some of the text before the cursor; what it shares
        // must end the way the change left it, or the cursor has moved or the
        // text was edited since, and deleting would take the wrong characters.
        let before = proxy.documentContextBeforeInput ?? ""
        let written = change.written
        guard !before.isEmpty, before.hasSuffix(String(written.suffix(before.count))) else {
            notice = .message("The text changed, so there's nothing to undo.")
            return
        }
        for _ in 0..<written.count { proxy.deleteBackward() }
        if case .polish(let original, _) = change { proxy.insertText(original) }
        notice = nil
    }

    /// The keyboard is going away: another keyboard may edit the text meanwhile,
    /// so a change is only undoable until then, and a Polish still running must
    /// not replace text in whatever field the keyboard shows up in next.
    func keyboardWillDisappear() {
        polishTask?.cancel()
        polishTask = nil
        lastChange = nil
    }
}
