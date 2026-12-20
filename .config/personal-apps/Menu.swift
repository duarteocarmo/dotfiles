import SwiftUI

// Command Line Tools can ship without the SwiftUI @State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct PersonalMenu: App {
    #if SPOTISKIP
    private let icon = menuIcon(spotify: true)
    #else
    private let icon = menuIcon(spotify: false)
    #endif

    @ViewBuilder private var panel: some View {
        #if SPOTISKIP
        SpotiSkipView()
        #else
        AtuinMenuView()
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            if #available(macOS 15, *) {
                panel.containerBackground(.ultraThinMaterial, for: .window)
            } else {
                panel
            }
        } label: {
            Image(nsImage: icon).accessibilityLabel(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Menu")
        }
        .menuBarExtraStyle(.window)
    }
}
