//
//  nbtcaApp.swift
//  nbtca
//
//  Created by 周敬博 on 2026/10/18.
//

import SwiftUI

@main
struct nbtcaApp: App {
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { CardClient.shared.clearPageCache() }
        }
    }
}
