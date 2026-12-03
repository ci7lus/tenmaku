import AppKit

/// The physical input filter remains active, so this notice never requires a click.
@MainActor
final class InputReleaseGuidancePanel {
    private var panel: NSPanel?
    private var label: NSTextField?

    func show(message: String) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 160),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Tenmaku"
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            let label = NSTextField(wrappingLabelWithString: "")
            label.font = .systemFont(ofSize: 16)
            label.alignment = .center
            label.preferredMaxLayoutWidth = 432
            label.translatesAutoresizingMaskIntoConstraints = false
            let view = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
                label.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
                label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
            ])
            panel.contentView = view
            self.panel = panel
            self.label = label
        }
        label?.stringValue = L10n.unlockInputPaused() + "\n\n" + message
        if let view = panel?.contentView {
            view.layoutSubtreeIfNeeded()
            panel?.setContentSize(NSSize(width: 480, height: max(160, view.fittingSize.height)))
        }
        if panel?.isVisible != true { panel?.center() }
        panel?.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
}
