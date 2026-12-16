import SwiftUI

extension View {
    func explicitBack() -> some View {
        toolbarVisibility(.visible, for: .navigationBar)
    }
}
