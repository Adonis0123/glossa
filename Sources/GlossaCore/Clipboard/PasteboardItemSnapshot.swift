import Foundation

public struct PasteboardItemSnapshot: Codable, Sendable, Equatable {
    public var representations: [Representation]

    public struct Representation: Codable, Sendable, Equatable {
        public var type: String
        public var data: Data

        public init(type: String, data: Data) {
            self.type = type
            self.data = data
        }
    }

    public init(representations: [Representation]) {
        self.representations = representations
    }
}
