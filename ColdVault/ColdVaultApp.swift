import SwiftUI

struct ColdRootView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var netGuard: NetworkGuard
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // The banner sits above the content in a stack. A safe-area inset would not move
            // the navigation bar, which then ends up hidden behind the banner.
            VStack(spacing: 0) {
                if netGuard.online { NetworkBanner() }
                Group {
                    switch session.phase {
                    case .onboarding: OnboardingView()
                    case .locked: UnlockView()
                    case .unlocked: MainView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Screens are never presented as sheets, so this cover hides everything
            // from the app switcher snapshot.
            if scenePhase != .active { PrivacyCover() }
        }
        .onChangeCompat(of: scenePhase) { phase in
            switch phase {
            case .background: session.didEnterBackground()
            case .active: session.didBecomeActive()
            default: break
            }
        }
    }
}

private struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill").font(.system(size: 64)).foregroundColor(.secondary)
                Text("冷钱包").font(.title2.bold()).foregroundColor(.secondary)
            }
        }
    }
}
