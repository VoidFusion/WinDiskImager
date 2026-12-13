// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import WinDiskImagerCore

@main
struct WinDiskImagerApp: App {
    @State private var model = AppModel()
    @State private var showAbout = false

    init() {
        // Needed when launched as a bare SwiftPM executable (no .app bundle).
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup(AppInfo.name) {
            ContentView(model: model)
                .frame(minWidth: 640, minHeight: 720)
                .sheet(isPresented: $showAbout) { AboutView() }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppInfo.name)") { showAbout = true }
            }
        }
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(AppInfo.name) \(AppInfo.version)").font(.title2.bold())
            ScrollView {
                Text(AppInfo.licenseNotice)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Link("GNU GPL v3", destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 460)
    }
}
