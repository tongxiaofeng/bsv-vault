import SwiftUI

extension View {
    /// `onChange` that compiles without a deprecation warning while iOS 16 is still supported:
    /// the single-parameter closure form was deprecated in iOS 17 and its replacement needs iOS 17.
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value) { _, new in action(new) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}
