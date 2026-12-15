# Keep engine credentials in an owner-only file

Without a Team ID, Keychain access tied to a build’s code hash can prompt for the login password after every update. Glossa keeps credentials out of Settings and uses an owner-only file instead. The directory mode is `0700` and the file mode is `0600`, so other processes running as the same user can still read the file.

## Migration

The first lookup of a missing legacy key can prompt once. Glossa records the attempt even if the lookup fails, and records explicit writes and deletions so an old value cannot return. Gemini has no legacy entry and skips migration.
