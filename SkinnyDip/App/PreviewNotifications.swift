import Foundation

extension Notification.Name {
    static let togglePreview = Notification.Name("skinnyDipTogglePreview")
    static let printDocument = Notification.Name("skinnyDipPrintDocument")
    /// Maximises or restores the Preview Card of the window in `object`, as
    /// its header button does. Posted by the drive harness (`DebugDrive`).
    static let togglePreviewZoom = Notification.Name("skinnyDipTogglePreviewZoom")
}
