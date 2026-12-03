import Foundation
@main struct LocalizationProbe {
    static func main() {
        print(L10n.text("Follow System"))
        print(L10n.text("Volume for %@","Example App"))
        print(L10n.text("Rendering to %@ · device playback is not verified","A deliberately long output device name for truncation checks"))
    }
}
