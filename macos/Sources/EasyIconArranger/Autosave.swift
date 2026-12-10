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
