import SwiftUI
import MarkupKit

enum MarkupTool: String, CaseIterable {
    case rect = "R", arrow = "A", text = "T", counter = "N", mosaic = "M", highlight = "H"

    var label: String {
        switch self {
        case .rect: "矩形"
        case .arrow: "箭头"
        case .text: "文字"
        case .counter: "序号"
        case .mosaic: "马赛克"
        case .highlight: "高亮"
        }
    }

    var icon: String {
        switch self {
        case .rect: "rectangle"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .counter: "1.circle"
        case .mosaic: "square.grid.3x3.fill"
        case .highlight: "highlighter"
        }
    }
}

struct MarkupToolbar: View {
    @ObservedObject var canvas: MarkupCanvasView
    let action: (CaptureDelivery) -> Void
    var allowsScroll = false
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            tool("选择 V", "cursorarrow", selected: canvas.tool == nil) { canvas.select(nil) }
            separator
            ForEach(MarkupTool.allCases, id: \.self) { item in
                tool("\(item.label) \(item.rawValue)", item.icon, selected: canvas.tool == item) { canvas.select(item) }
            }
            Menu {
                tint("橙色", 255, 105, 42)
                tint("红色", 220, 48, 60)
                tint("蓝色", 30, 102, 220)
                tint("黄色", 255, 226, 30)
                tint("黑色", 25, 25, 25)
                tint("白色", 255, 255, 255)
                Divider()
                ForEach([2, 4, 8, 16], id: \.self) { width in
                    Button("\(width) pt") { canvas.lineWidth = CGFloat(width) }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .frame(width: SilkTheme.hitSize, height: SilkTheme.hitSize)
                    .contentShape(.rect)
            }
            .menuIndicator(.hidden)
            .frame(width: SilkTheme.hitSize, height: SilkTheme.hitSize)
            .accessibilityLabel("颜色与粗细")
            .help("颜色与粗细")
            separator
            tool("撤销 ⌘Z", "arrow.uturn.backward") { canvas.undo() }
            tool("重做 ⇧⌘Z", "arrow.uturn.forward") { canvas.redo() }
            separator
            tool("贴图 P", "pin") { action(.pin) }
            tool("OCR O", "text.viewfinder") { action(.ocr) }
            tool("拷贝 ⌘C", "document.on.document") { action(.copy) }
            tool("存储 ⌘S", "arrow.down.to.line") { action(.save) }
            if allowsScroll { tool("长截图 S", "rectangle.expand.vertical") { action(.scroll) } }
            separator
            tool("取消 Esc", "xmark", run: cancel)
        }
        .font(.system(size: 16, weight: .medium))
        .buttonStyle(.plain)
        .padding(4)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(4)
    }

    private var separator: some View {
        Divider().frame(height: 20).padding(.horizontal, 2).accessibilityHidden(true)
    }

    private func tint(_ title: String, _ red: UInt8, _ green: UInt8, _ blue: UInt8) -> some View {
        Button(title) { canvas.color = MarkupColor(red: red, green: green, blue: blue) }
    }

    private func tool(_ label: String, _ icon: String, selected: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .frame(width: 36, height: 36)
                .background(selected ? SilkTheme.actionFill : .clear, in: .circle)
                .frame(width: SilkTheme.hitSize, height: SilkTheme.hitSize)
                .contentShape(.rect)
        }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
