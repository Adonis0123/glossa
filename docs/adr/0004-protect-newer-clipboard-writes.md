# Preserve newer clipboard writes during Selection Translate

Some apps draw a selection that Accessibility cannot read. Glossa can simulate Copy when it can first save every pasteboard representation. Restoring unconditionally could erase a newer copy made by the user.

Glossa accepts a single change while the target stays in front and checks the source marker when present. Without a marker, attribution is best effort. A second change invalidates the read and prevents restoration. A timed-out Copy can still arrive late, so the next simulated Copy waits for the late-write watch to end.
