import AppKit
import SwiftUI

/// Automatic save: when it is on, every change is written to the iPhone a
/// moment after the last edit, without asking. Layouts the iPhone would
/// refuse (a full page or Dock) wait until they are fixed. Every automatic
/// save still makes a backup first; only the latest 20 of those are kept.
enum Autosave {
    static let key = "autosave"
    static let delay: Duration = .seconds(2)

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
}

extension AppStore {
    /// Plans an automatic save after the last edit; a newer edit restarts the
    /// wait. `onConflict` is called when the iPhone changed meanwhile.
    func scheduleAutosave(onConflict: @escaping @MainActor (SaveOutcome) -> Void) {
        autosaveTask?.cancel()
        guard Autosave.isOn, dirty else { return }
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: Autosave.delay)
            guard !Task.isCancelled, let self else { return }
            // wait while a drag or another save is under way, or the layout
            // would not be accepted by the iPhone
            guard Autosave.isOn, self.dirty, self.dragging == nil, !self.busy, self.problems.isEmpty else { return }
            let outcome = await self.save(auto: true)
            switch outcome {
            case .ok:
                if self.dirty { self.scheduleAutosave(onConflict: onConflict) }
            default:
                onConflict(outcome)
            }
        }
    }
}

/// A floppy disk icon for the autosave switch (SF Symbols has none): an
/// outline when autosave is off, filled when it is on. A template image, so
/// the toolbar tints it like a symbol.
enum FloppyIcon {
    static func image(filled: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 2.5, y: 2.5))
            body.line(to: NSPoint(x: 12.8, y: 2.5))
            body.line(to: NSPoint(x: 15.5, y: 5.2))
            body.line(to: NSPoint(x: 15.5, y: 15.5))
            body.line(to: NSPoint(x: 2.5, y: 15.5))
            body.close()
            body.lineJoinStyle = .round
            let shutter = NSRect(x: 5.2, y: 2.5, width: 6.6, height: 4.3)
            let slot = NSRect(x: 9, y: 3.4, width: 1.6, height: 2.5)
            let label = NSRect(x: 4.8, y: 9.8, width: 8.4, height: 5.7)
            NSColor.black.set()
            if filled {
                let p = NSBezierPath()
                p.append(body)
                p.append(NSBezierPath(rect: NSRect(x: 5.4, y: 4, width: 6.4, height: 3.4)))
                p.append(NSBezierPath(roundedRect: NSRect(x: 4.6, y: 9.6, width: 8.8, height: 4.4), xRadius: 0.8, yRadius: 0.8))
                p.windingRule = .evenOdd
                p.fill()
                NSBezierPath(rect: NSRect(x: 9, y: 4, width: 1.6, height: 3.4)).fill()
            } else {
                body.lineWidth = 1.4
                body.stroke()
                let s = NSBezierPath()
                s.move(to: NSPoint(x: shutter.minX, y: shutter.minY))
                s.line(to: NSPoint(x: shutter.minX, y: shutter.maxY))
                s.line(to: NSPoint(x: shutter.maxX, y: shutter.maxY))
                s.line(to: NSPoint(x: shutter.maxX, y: shutter.minY))
                s.lineWidth = 1.2
                s.stroke()
                NSBezierPath(rect: slot).fill()
                let l = NSBezierPath(roundedRect: label.insetBy(dx: 0, dy: 0), xRadius: 0.8, yRadius: 0.8)
                l.lineWidth = 1.2
                l.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}
