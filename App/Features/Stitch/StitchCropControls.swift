import StitchKit
import SwiftUI

struct StitchCropControls: View {
    let crop: StitchCrop
    let height: Int
    @Binding var edge: VerticalEdge
    let update: (StitchCrop) -> Void
    let cancel: () -> Void
    let finish: () -> Void

    private var removed: Int { edge == .top ? crop.top : crop.bottom }
    private var limit: Int { height - (edge == .top ? crop.bottom : crop.top) - 1 }

    private var removal: Binding<Double> {
        Binding(
            get: { Double(removed) },
            set: { value in
                var next = crop
                if edge == .top { next.top = Int(value) }
                else { next.bottom = Int(value) }
                update(next)
            }
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("取消", action: cancel)
                Spacer()
                Text("裁剪首尾").font(.headline)
                Spacer()
                Button("完成", action: finish).fontWeight(.semibold)
            }
            Picker("裁剪位置", selection: $edge) {
                Text("顶部").tag(VerticalEdge.top)
                Text("底部").tag(VerticalEdge.bottom)
            }
            .pickerStyle(.segmented)

            HStack {
                if limit > 0 {
                    Slider(value: removal, in: 0...Double(limit), step: 1) {
                        Text(edge == .top ? "裁掉顶部" : "裁掉底部")
                    }
                    .accessibilityValue("\(removed) 像素")
                }
                Text("\(removed) 像素")
                    .font(.subheadline.monospacedDigit())
                Button("重置") { update(StitchCrop()) }
                    .disabled(crop == StitchCrop())
            }
        }
        .padding()
        .background(.regularMaterial)
    }
}
