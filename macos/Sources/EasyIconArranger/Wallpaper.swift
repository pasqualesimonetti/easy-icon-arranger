import SwiftUI

/// A decorative wallpaper behind the pages, drawn by the app. The phone does
/// not share its real wallpaper over USB (only a snapshot with the icons on
/// it), so the app shows its own design instead; it never changes the phone.
enum Wallpaper {
    static let key = "showWallpaper"
}

/// Background of a page card: a soft mesh gradient, slightly darkened so that
/// the white labels stay readable, as on the iPhone.
struct WallpaperBackground: View {
    var body: some View {
        ZStack {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.45], [0.62, 0.52], [1, 0.4],
                [0, 1], [0.45, 1], [1, 1],
            ], colors: [
                Color(red: 0.13, green: 0.25, blue: 0.62), Color(red: 0.30, green: 0.22, blue: 0.66), Color(red: 0.55, green: 0.24, blue: 0.62),
                Color(red: 0.10, green: 0.50, blue: 0.72), Color(red: 0.62, green: 0.32, blue: 0.70), Color(red: 0.93, green: 0.42, blue: 0.50),
                Color(red: 0.07, green: 0.30, blue: 0.48), Color(red: 0.95, green: 0.55, blue: 0.40), Color(red: 0.98, green: 0.72, blue: 0.42),
            ])
            Color.black.opacity(0.2)
        }
        .allowsHitTesting(false)
    }
}
