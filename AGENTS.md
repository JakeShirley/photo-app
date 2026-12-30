# macOS UI

Prefer Apple's native controls and standard macOS interactions. Check what AppKit
and AVKit already support before building a custom control.

When a feature needs custom UI, keep native controls where possible and avoid
duplicating the same action or information. For example, use `AVPlayerView`'s
native controls for all video playback. Show the custom Slo-mo range editor
only in edit mode, in place of the native scrubber, never alongside it.
