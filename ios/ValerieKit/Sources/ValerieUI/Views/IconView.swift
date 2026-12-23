#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The colors of the app's icon on the Home Screen. `ios/scripts/make-icon.sh` draws them.
struct IconView: View {
    static let names = ["Night", "Paper", "Ink", "Coral", "Moss"]

    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var now = UIApplication.shared.alternateIconName

    var body: some View {
        Form {
            Section {
                ForEach(Self.names, id: \.self) { n in
                    let id = n == "Night" ? nil : "AppIcon-\(n)", chosen = now == id
                    Button { pick(id) } label: {
                        HStack(spacing: 14) {
                            Image("Icon-\(n)", bundle: .main).resizable().scaledToFit().frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(look.text.opacity(0.1)) }
                                .accessibilityHidden(true)
                            Text(LocalizedStringKey(n)).foregroundStyle(look.text)
                            Spacer()
                            if chosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(look.accentText).accessibilityHidden(true) }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier("icon-\(n)")
                }
            }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("App Icon").navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ id: String?) {
        guard id != now else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(id)
                now = id
                browser.feel(.snap)
            } catch {
                Log.line("icon", "changing it failed: \(error)")
                browser.feel(.failed)
            }
        }
    }
}
#endif
