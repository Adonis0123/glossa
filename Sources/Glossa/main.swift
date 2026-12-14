import AppKit
import Darwin
import Foundation
import GlossaCapture
import GlossaCore

let bundle = Bundle.main
#if DEBUG
let usesPreview = ProcessInfo.processInfo.environment["GLOSSA_STUBS"] == "1"
#else
let usesPreview = false
#endif
guard LaunchContext.allows(
    bundle: bundle.bundleURL, identifier: bundle.bundleIdentifier,
    executable: bundle.executableURL, parent: getppid(), preview: usesPreview
) else {
    FileHandle.standardError.write(Data("Launch the app bundle with open or use scripts/preview.sh.\n".utf8))
    exit(64)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    // GLOSSA_STUBS=1 runs the UI against fakes, for screenshots and UI work without permissions.
    let variables = ProcessInfo.processInfo.environment
    var environment: AppEnvironment = usesPreview ? .stubbed() : .live()
    // GLOSSA_DEBUG_REAL_OCR=1 reads real images with on-device Vision while engines stay stubbed.
    if variables["GLOSSA_DEBUG_REAL_OCR"] == "1" { environment.imageText = VisionImageTextReader() }
    let delegate: AppDelegate
    if usesPreview {
        guard let defaults = UserDefaults(suiteName: PreviewSandbox.name) else { exit(70) }
        let store = SettingsStore(defaults: defaults)
        let automatic = variables["GLOSSA_DEBUG_SCENE"] != nil
        if automatic {
            if let theme = variables["GLOSSA_DEBUG_THEME"].flatMap(ColorTheme.init(rawValue:)) {
                store.colorTheme = theme
            }
            let kind = variables["GLOSSA_DEBUG_ENGINE"].flatMap(EngineKind.init(rawValue:))
                ?? (variables["GLOSSA_DEBUG_SCENE"] == "hover" || variables["GLOSSA_DEBUG_SCENE"]?.hasPrefix("pick") == true
                    ? .apple : .claudeCode)
            store.chooseEngine(variables["GLOSSA_DEBUG_REAL_TRANSLATION"] == "1" ? .apple : kind)
            switch variables["GLOSSA_DEBUG_SCENE"] {
            case "imageText", "imageEdit": store.imageViewMode = .text
            case "imageSingle": store.imageViewMode = .translated
            default: break
            }
            store.hasShownOnboarding = true
        }
        let board = PreviewSandbox.board
        delegate = AppDelegate(environment: environment, store: store, pasteboard: board)
    } else {
        delegate = AppDelegate(environment: environment)
    }
    #else
    let delegate = AppDelegate(environment: .live())
    #endif
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
