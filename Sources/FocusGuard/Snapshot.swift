import AppKit
import SwiftUI

/// `FocusGuard --snapshot <tab> out.png` — renders the real menu offscreen, sized the way MenuBarExtra sizes it.
enum Snapshot {
    @MainActor static func run(out: String) {
        AppState.shared.seedActivityForSnapshot()
        let view = MenuView().environmentObject(AppState.shared)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            print("fitting size: \(Int(size.width))x\(Int(size.height)) → \(out)")
            exit(0)
        }
    }

    /// `--snapshot out.png --tab review` — the weekly review window with sample urges.
    @MainActor static func runReview(out: String) {
        AppState.shared.seedUrgesForSnapshot()
        let host = NSHostingView(rootView: UrgeReviewView().environmentObject(AppState.shared).frame(width: 760, height: 1500))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 1500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        host.layoutSubtreeIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            exit(0)
        }
    }
}
