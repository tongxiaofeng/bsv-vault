import SwiftUI

/// The strip at the top of every setup screen: back, where you are, how far along.
struct WizardHeader: View {
    let title: String
    let step: Int
    let total: Int
    /// Nil hides the back button (first screen, or while something is being saved).
    let onBack: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button {
                    onBack?()
                } label: {
                    Label("返回", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                }
                .opacity(onBack == nil ? 0 : 1)
                .disabled(onBack == nil)
                Spacer()
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(step) / \(total)").font(.subheadline).monospacedDigit().foregroundColor(.secondary)
                    .accessibilityLabel(Text("第 \(step) 步，共 \(total) 步"))
            }
            ProgressView(value: Double(step), total: Double(total))
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 4)
        // Pinned chrome does not scroll: past this size it would crowd out the content.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// A full-width primary button pinned above the home indicator.
struct WizardFooter<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 10) { content }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.bar)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

struct WizardPrimaryButtonStyle: ButtonStyle {
    var color: Color = .accentColor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background((isEnabled ? color : Color.gray).opacity(configuration.isPressed ? 0.7 : 1),
                        in: RoundedRectangle(cornerRadius: 14))
    }
}

enum WizardSteps {
    /// Mode choice is step 1 in both paths.
    static let coldTotal = 9
    static let hotTotal = 5
}
