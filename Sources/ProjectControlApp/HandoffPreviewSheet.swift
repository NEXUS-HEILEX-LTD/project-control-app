import AppKit
import ProjectControlCore
import SwiftUI
import UniformTypeIdentifiers

/// The exact text of a handoff, before the owner copies or saves it.
struct HandoffPreviewSheet: View {
    let preview: HandoffPackagePreview
    /// Records the owner's copy or save-and-open decision.
    let recordAudit: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pendingAction: PendingAction?
    @State private var actionError: String?

    private enum PendingAction {
        case copy
        case saveAndOpen
    }

    private var isConfirmingAction: Binding<Bool> {
        Binding(
            get: { pendingAction != nil },
            set: { isPresented in
                if !isPresented { pendingAction = nil }
            }
        )
    }

    var body: some View {
        SheetFrame(title: "Handoff preview", subtitle: "A redacted summary of this project at one exact revision. Nothing is sent by itself.") {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    Text(preview.text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                .background(Palette.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if let actionError { Notice(actionError) }
            }.padding(.horizontal, 20).padding(.bottom, 16)
        } actions: {
            Text("Revision \(preview.package.repository.revision.prefix(12)), \(preview.encodedJSON.count.formatted(.byteCount(style: .file)))")
                .font(.callout).foregroundStyle(.secondary).help(preview.package.repository.revision)
            Spacer()
            Button("Copy JSON…") { pendingAction = .copy }.accessibilityIdentifier("project-control.handoff-copy")
            Button("Save and open…") { pendingAction = .saveAndOpen }.accessibilityIdentifier("project-control.handoff-save-open")
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(width: 720, height: 560)
        .accessibilityIdentifier("project-control.handoff-sheet")
        .confirmationDialog(
            "Give this handoff to another app?",
            isPresented: isConfirmingAction,
            titleVisibility: .visible
        ) {
            if pendingAction == .copy {
                Button("Copy") { copyToPasteboard() }
            } else if pendingAction == .saveAndOpen {
                Button("Choose a file and open it") { saveAndOpen() }
            }
            Button("Cancel", role: .cancel) { pendingAction = nil }
        } message: {
            Text("Paths, secrets, and addresses are taken out, and it is valid only for this exact revision. Read the preview first.")
        }
    }

    @MainActor
    private func copyToPasteboard() {
        pendingAction = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(preview.text, forType: .string) else {
            actionError = "The handoff could not be copied to the pasteboard."
            return
        }
        recordAudit("Copied a handoff package", "")
        actionError = nil
    }

    @MainActor
    private func saveAndOpen() {
        pendingAction = nil
        let panel = NSSavePanel()
        panel.title = "Save Bounded Handoff Package"
        panel.nameFieldStringValue = "project-control-handoff.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Save and Open"
        guard panel.runModal() == .OK, let destination = panel.url else {
            return
        }
        do {
            try preview.encodedJSON.write(to: destination, options: .atomic)
            guard NSWorkspace.shared.open(destination) else {
                throw CocoaError(.fileNoSuchFile)
            }
            recordAudit("Saved and opened a handoff package", destination.path)
            actionError = nil
        } catch {
            actionError = "The confirmed handoff could not be saved and opened."
        }
    }
}
