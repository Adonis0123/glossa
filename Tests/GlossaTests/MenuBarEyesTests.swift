import Testing
@testable import Glossa

@MainActor @Test func menuBarEyesWorkUntilTheLastJobEndsAndSmileOnSuccess() {
    let eyes = MenuBarEyes()
    eyes.isAsleep = true
    #expect(eyes.mood == .asleep)
    eyes.report(.busy, from: .writing)
    eyes.report(.busy, from: .image)
    eyes.report(.succeeded, from: .writing)
    #expect(eyes.mood == .working)
    eyes.report(.none, from: .image)
    #expect(eyes.mood == .asleep)
    eyes.report(.succeeded, from: .popover)
    #expect(eyes.mood == .asleep)
    eyes.report(.busy, from: .popover)
    eyes.report(.succeeded, from: .popover)
    #expect(eyes.mood == .happy)
    eyes.follow(.image) { .busy }
    #expect(eyes.mood == .working)
    eyes.unfollow(.image)
    #expect(eyes.mood == .asleep)
}
