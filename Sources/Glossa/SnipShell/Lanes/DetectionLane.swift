import GlossaCapture

enum DetectionLane {
    static func makeDetector() -> any RegionDetecting { WindowRegions() }
}

extension WindowRegions: RegionDetecting {}
