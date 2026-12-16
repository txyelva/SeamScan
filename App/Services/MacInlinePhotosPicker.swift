import PhotosUI
import SwiftUI

enum MacInlinePhotosPicker {
    static var isEnabled: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SCANSEW_FORCE_INLINE_PHOTOS_PICKER"] == "1" {
            return true
        }
        #endif
        return ProcessInfo.processInfo.isiOSAppOnMac
    }
}

extension View {
    func macInlineSinglePhotoPicker(
        isPresented: Binding<Bool>,
        selection: Binding<PhotosPickerItem?>,
        title: String,
        matching filter: PHPickerFilter
    ) -> some View {
        macInlinePhotosPicker(
            isPresented: isPresented,
            selection: Binding(
                get: { selection.wrappedValue.map { [$0] } ?? [] },
                set: { selection.wrappedValue = $0.first }
            ),
            initial: [], title: title, confirmation: { $0.isEmpty ? nil : "使用" }
        ) { draft in
            PhotosPicker(selection: draft, maxSelectionCount: 1, selectionBehavior: .continuous,
                         matching: filter, preferredItemEncoding: .current) {
                Text(title)
            }
        }
    }

    func macInlinePhotosPicker<Selection, Picker: View>(
        isPresented: Binding<Bool>,
        selection: Binding<Selection>,
        initial: Selection,
        title: String,
        confirmation: @escaping (Selection) -> String?,
        @ViewBuilder picker: @escaping (Binding<Selection>) -> Picker
    ) -> some View {
        modifier(MacInlinePhotosPickerSheet(
            isPresented: isPresented, selection: selection, initial: initial,
            title: title, confirmation: confirmation, picker: picker
        ))
    }
}

private struct MacInlinePhotosPickerSheet<Selection, Picker: View>: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var selection: Selection
    @State private var confirmedSelection: Selection?
    let initial: Selection
    let title: String
    let confirmation: (Selection) -> String?
    let picker: (Binding<Selection>) -> Picker

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: {
            // Hand off only after the sheet closes, so callers can present their editor.
            if let confirmedSelection {
                self.confirmedSelection = nil
                selection = confirmedSelection
            }
        }) {
            MacInlinePhotosPickerContent(
                draft: initial, title: title, confirmation: confirmation, picker: picker,
                onConfirm: { confirmedSelection = $0 }
            )
        }
    }
}

private struct MacInlinePhotosPickerContent<Selection, Picker: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: Selection
    @State private var showsBrowsingControls = false
    let title: String
    let confirmation: (Selection) -> String?
    let picker: (Binding<Selection>) -> Picker
    let onConfirm: (Selection) -> Void

    var body: some View {
        NavigationStack {
            picker($draft)
                .photosPickerStyle(.inline)
                // The system puts search and album navigation in its accessories.
                .photosPickerAccessoryVisibility(
                    showsBrowsingControls ? .visible : .hidden, edges: [.top, .bottom]
                )
                .photosPickerDisabledCapabilities([.stagingArea, .selectionActions])
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showsBrowsingControls.toggle()
                        } label: {
                            Label(
                                showsBrowsingControls ? "隐藏搜索与相册" : "搜索与相册",
                                systemImage: "magnifyingglass"
                            )
                            .labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        let label = confirmation(draft)
                        Button(label ?? "完成") {
                            onConfirm(draft)
                            dismiss()
                        }
                        .disabled(label == nil)
                    }
                }
        }
    }
}
