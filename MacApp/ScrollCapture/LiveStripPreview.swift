import SwiftUI

struct LiveStripPreview: View {
    let strips: [CGImage]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(strips.indices, id: \.self) { index in
                        Image(decorative: strips[index], scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.hidden)
            .onChange(of: strips.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
        .frame(width: 124, height: 210)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityLabel("长图实时预览")
    }
}
