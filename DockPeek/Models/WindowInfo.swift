import AppKit
import Observation

@Observable
final class WindowInfo: Identifiable {
    let id: CGWindowID
    let title: String
    let bounds: CGRect
    let ownerPID: pid_t
    let ownerName: String
    let isOnScreen: Bool
    let isMinimized: Bool
    var thumbnail: NSImage?

    init(id: CGWindowID, title: String, bounds: CGRect, ownerPID: pid_t, ownerName: String,
         isOnScreen: Bool, isMinimized: Bool, thumbnail: NSImage?) {
        self.id = id
        self.title = title
        self.bounds = bounds
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.isOnScreen = isOnScreen
        self.isMinimized = isMinimized
        self.thumbnail = thumbnail
    }

    var displayTitle: String {
        title.isEmpty ? ownerName : title
    }
}
