import Foundation
import FamilyControls

/// Persists the user's `FamilyActivitySelection` (Instagram token) inside the shared App Group
/// so `ActivityMonitorExtension` can monitor and optionally shield the exact same token.
/// Linked ONLY into `InstaPulse` and `ActivityMonitorExtension`.
public enum ScreenTimeSelectionStore {
    public static func loadSelection(from store: SharedStore = .shared) -> FamilyActivitySelection {
        guard let data = store.defaults?.data(forKey: AppConstants.DefaultsKey.selectedActivitySelectionData),
              let selection = try? PropertyListDecoder().decode(FamilyActivitySelection.self, from: data) else {
            return FamilyActivitySelection()
        }
        return selection
    }

    public static func saveSelection(_ selection: FamilyActivitySelection, to store: SharedStore = .shared) {
        guard let data = try? PropertyListEncoder().encode(selection) else { return }
        store.defaults?.set(data, forKey: AppConstants.DefaultsKey.selectedActivitySelectionData)
    }

    public static func hasSelection(in store: SharedStore = .shared) -> Bool {
        let selection = loadSelection(from: store)
        return !selection.applicationTokens.isEmpty
            || !selection.categoryTokens.isEmpty
            || !selection.webDomainTokens.isEmpty
    }
}
