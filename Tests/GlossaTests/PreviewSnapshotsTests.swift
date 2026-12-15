import Foundation
import Testing
@testable import Glossa

@Test func previewBatchJobResolvesOverridesAndEnvironmentFallbacks() {
    let env: [String: String] = [
        "GLOSSA_DEBUG_DARK": "1",
        "GLOSSA_DEBUG_ENGINE": "claudeCode",
        "GLOSSA_DEBUG_THEME": "teal",
        "GLOSSA_DEBUG_LANGUAGE": "en",
        "GLOSSA_DEBUG_COMPACT": "1",
        "GLOSSA_DEBUG_IMAGE": "/tmp/sample.png",
        "GLOSSA_DEBUG_REAL_OCR": "1",
        "GLOSSA_DEBUG_REAL_TRANSLATION": "1",
        "GLOSSA_PREVIEW_TIMES": "0.5,1.5",
    ]

    let inherited = PreviewSnapshots.Configuration.resolve(
        PreviewSnapshots.Job(scene: "hover", output: "/tmp/hover-dark"),
        environment: env
    )
    #expect(inherited.scene == "hover")
    #expect(inherited.output == "/tmp/hover-dark")
    #expect(inherited.dark == true)
    #expect(inherited.times == [0.5, 1.5])
    #expect(inherited.engine == "claudeCode")
    #expect(inherited.theme == "teal")
    #expect(inherited.language == "en")
    #expect(inherited.compact == true)
    #expect(inherited.image == "/tmp/sample.png")
    #expect(inherited.realOCR == true)
    #expect(inherited.realTranslation == true)

    let overridden = PreviewSnapshots.Configuration.resolve(
        PreviewSnapshots.Job(
            scene: "settings",
            output: "/tmp/settings-light",
            dark: false,
            times: [-1, 1.6, 120],
            engine: "apple",
            theme: "indigo",
            language: "zh-Hans",
            compact: false,
            realOCR: false,
            realTranslation: false
        ),
        environment: env
    )
    #expect(overridden.dark == false)
    #expect(overridden.times == [1.6])
    #expect(overridden.engine == "apple")
    #expect(overridden.theme == "indigo")
    #expect(overridden.language == "zh-Hans")
    #expect(overridden.compact == false)
    #expect(overridden.realOCR == false)
    #expect(overridden.realTranslation == false)

    let invalidTimes = PreviewSnapshots.Configuration.resolve(
        PreviewSnapshots.Job(scene: "pick", output: "/tmp/pick", times: [-5, 999]),
        environment: [:]
    )
    #expect(invalidTimes.times == [1.1])
}

@Test func previewBatchManifestLoadsOrderedJobs() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("glossa-batch-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let json = """
    [
      {"scene": "hover", "output": "/tmp/hover-light", "dark": false, "times": [1.6]},
      {"scene": "settings", "output": "/tmp/settings-dark", "dark": true, "times": [1.6], "engine": "apple", "language": "zh-Hans"}
    ]
    """
    try Data(json.utf8).write(to: url)
    let jobs = try PreviewSnapshots.loadBatch(from: url.path)
    try #require(jobs.count == 2)
    #expect(jobs[0] == PreviewSnapshots.Job(scene: "hover", output: "/tmp/hover-light", dark: false, times: [1.6]))
    #expect(jobs[1] == PreviewSnapshots.Job(
        scene: "settings", output: "/tmp/settings-dark", dark: true, times: [1.6], engine: "apple", language: "zh-Hans"
    ))
}

@Test func previewInstallationSourceTracksActiveDebugScene() {
    #expect(LaunchContext.previewInstallationSource(for: "onboardingDisk") == .readOnly)
    #expect(LaunchContext.previewInstallationSource(for: "onboardingRelocated") == .translocated)
    #expect(LaunchContext.previewInstallationSource(for: "onboarding") == nil)
    #expect(LaunchContext.previewInstallationSource(for: "hover") == nil)
    #expect(LaunchContext.previewInstallationSource(for: nil) == nil)
}

@Test @MainActor func popoverSizeResetsToDefaultsBetweenBatchJobs() {
    let hover = PopoverSize(defaults: nil, input: false)
    hover.width = 820
    hover.translationHeight = 420
    hover.heightIsFixed = true
    hover.isResizing = true
    hover.resetToDefaults()
    #expect(hover.width == PopoverView.width)
    #expect(hover.translationHeight == 280)
    #expect(hover.heightIsFixed == false)
    #expect(hover.isResizing == false)

    let input = PopoverSize(defaults: nil, input: true)
    input.width = PopoverSize.splitThreshold
    input.translationHeight = 360
    input.heightIsFixed = false
    input.isResizing = true
    input.resetToDefaults()
    #expect(input.width == 780)
    #expect(input.translationHeight == 152)
    #expect(input.heightIsFixed == true)
    #expect(input.isResizing == false)
}
