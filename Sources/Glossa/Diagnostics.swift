import os

// WHY: Logs must never include Source Text, translations or secrets.
enum Diagnostics {
    static let log = Logger(subsystem: "io.github.adonis0123.glossa", category: "app")
}
