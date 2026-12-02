import SwiftUI
import UIKit

@main
struct OndeApp: App {
    init() {
        let t0 = Date()
        // Session InnerTube + connexions préchauffées en tâche de fond, dès la première milliseconde.
        Task.detached(priority: .userInitiated) { await API.shared.warmUp() }
        _ = Player.shared // session audio, écran de verrouillage, reprise de la dernière file
        _ = HomeStore.shared // contenu précédent lu sur disque : l'accueil s'affiche instantanément

        UINavigationBar.appearance().tintColor = .white
        StarterPlaylists.ensure() // playlist « Full Lagui · Theodora · Gazo · Bouss », créée une fois en arrière-plan
        Metrics.log("lancement : état restauré en \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        #if DEBUG
        Autotest.startIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
        }
    }
}
