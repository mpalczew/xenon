import SwiftUI
import UIKit
import XenonClient

@main
struct XenonApp: App {
    private let store = HostStore.live(keychainService: "io.nimbusdev.xenon")

    var body: some Scene {
        WindowGroup {
            RootShellView(store: store)
        }
    }
}

@MainActor
enum DeviceLabel {
    static func current() -> String {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return "\(name) (Xenon)" }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad (Xenon)" : "iPhone (Xenon)"
    }
}
