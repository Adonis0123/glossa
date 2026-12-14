import os

/// State-only diagnostics in the unified log (`log stream --predicate 'subsystem == "io.github.adonis0123.glossa"'`).
/// Never log Source Text, translations or secrets: only kinds, routes and error cases.
enum Diagnostics {
    static let log = Logger(subsystem: "io.github.adonis0123.glossa", category: "app")
}
