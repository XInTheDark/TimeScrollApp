import SwiftUI
import AppKit

/// Keys in the timeline window: stepping through snapshots, deleting one, and the range selection's own keys.
extension TimelineUnifiedView {
    func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // The monitor is app-wide: leave keys alone in Settings, sheets and popovers so arrow
            // keys keep working there and Delete never offers to delete a snapshot.
            guard let window = hostWindow.window, event.window === window, window.attachedSheet == nil else {
                return event
            }
            // If typing in the search field (NSTextView), intercept Cmd+Return to run Search & Jump
            let isReturn = event.keyCode == 36 || event.keyCode == 76
            if window.firstResponder is NSTextView, isReturn, event.modifierFlags.contains(.command) {
                searchAndJump()
                return nil
            }
            // While a range is being selected, Escape and Delete are its own.
            if !rangeSelection.isActive, handleSearchKey(event, in: window) { return nil }
            if let first = window.firstResponder as? NSTextView {
                // The search field has focus on launch; while it is empty, left/right still navigate.
                let isArrow = event.keyCode == 123 || event.keyCode == 124
                guard isArrow, first.string.isEmpty else { return event }
            }
            // The range's date fields use arrow keys and Delete themselves.
            if window.firstResponder is NSDatePicker { return event }
            // Ignore other modified keypresses
            if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) || event.modifierFlags.contains(.control) {
                return event
            }
            if rangeSelection.isActive {
                switch event.keyCode {
                case 53: // escape
                    rangeSelection.end()
                    return nil
                case 51, 117: // delete, forward delete
                    rangeSelection.requestDelete()
                    return nil
                default:
                    break
                }
            }
            // The results cover the timeline, whose keys would move or delete things unseen.
            if showingResults { return event }
            if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               model.activeDisplayFrames.count > 1,
               let chars = event.charactersIgnoringModifiers, chars.count == 1 {
                if chars == "0" {
                    model.toggleAllDisplaysMode()
                    return nil
                }
                if let digit = Int(chars), (1...9).contains(digit),
                   digit <= model.activeDisplayFrames.count {
                    model.selectDisplay(shortcutNumber: digit)
                    return nil
                }
            }
            switch event.keyCode {
            case 123: // left
                if model.canStepOlder { model.prev(); return nil }
            case 124: // right
                if model.canStepNewer { model.next(); return nil }
            case 51, 117: // delete, forward delete
                if let sel = model.selected {
                    ConfirmationAlert.askToDeleteSnapshot(on: window) { model.deleteSnapshot(id: sel.id) }
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    func removeKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }
}
