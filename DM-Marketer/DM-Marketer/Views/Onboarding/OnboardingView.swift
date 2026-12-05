import SwiftUI
import SwiftData

/// First run: pick what you're promoting, talk or paste about it, check the card, done.
/// No info pages; privacy is a footer line and pinning the share sheet is on the last screen.
struct OnboardingView: View {
    @AppStorage("hasOnboarded") private var hasOnboarded = false
    @State private var saved: Topic?

    var body: some View {
        if let saved {
            DoneView(name: saved.name) { hasOnboarded = true }
                .transition(.move(edge: .trailing))
        } else {
            PromotionFlow(showsMascot: true) { topic in
                withAnimation { saved = topic }
            }
        }
    }
}

private struct DoneView: View {
    let name: String
    let onStart: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            YapMascot(size: 150)
            VStack(spacing: 8) {
                Text("You're set")
                    .font(.largeTitle.weight(.bold))
                Text("Next time you see a post where \(name) fits, share it to SlydeBack.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 14) {
                step(1, "square.and.arrow.up", "In X or Safari, tap Share")
                step(2, "ellipsis", "Scroll right, tap More")
                step(3, "pin.fill", "Pin SlydeBack to the top")
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            Spacer()

            Button(action: onStart) {
                Text("Start")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .foregroundStyle(.white)
                    .background(LinearGradient.cfPrimary, in: Capsule())
            }
        }
        .padding(24)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func step(_ n: Int, _ symbol: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Text("\(n)")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.cfLip, in: Circle())
            Text(text).font(.body.weight(.medium))
            Spacer()
            Image(systemName: symbol).foregroundStyle(.secondary)
        }
    }
}
