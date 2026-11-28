# Photo App

A fast native macOS photo culler: add folders, skim thumbnails, view full screen, and move rejects to the Trash.

Built with Swift + AppKit + ImageIO (hardware-accelerated JPEG/HEIC decode, native RAW support incl. Sony ARW).

## Build

```sh
./build.sh            # builds "build/Photo App.app"
./build.sh --install  # also copies it to /Applications
```

## Usage

| Where  | Key | Action |
|--------|-----|--------|
| Anywhere | ⌘O | Add folder (or drag folders onto the sidebar) |
| Grid | Return / Space / double-click | Open viewer |
| Grid | ⌘+ / ⌘− | Thumbnail size |
| Grid & viewer | Delete or ⌘⌫ | Move to Trash |
| Grid & viewer | ⌘Z | Undo last Move to Trash |
| Viewer | ← → ↑ ↓ / Space / trackpad swipe / scroll | Previous / next |
| Viewer | Home / End | First / last |
| Viewer | F, ⌃⌘F, double-click | Toggle full screen |
| Viewer | I | Toggle the control bar |
| Viewer | Esc | Exit full screen, then close viewer |
| Anywhere | ⇧⌘R | Show in Finder |

## Viewer controls

Moving the mouse shows a small control bar (back to grid, previous/next, filename and position, trash, full screen). It fades out after a few seconds.

## Auto-refresh

The open folder is watched. Photos added or removed outside the app show up immediately, without losing your selection or place. Files still being copied appear once they finish.

## Performance notes

- Thumbnails use the embedded preview when it's big enough (instant for RAW), decoded in parallel and cached.
- The viewer decodes at screen resolution, not full sensor resolution, and prefetches the next 4 photos in your direction of travel.
- RAW files show their embedded JPEG preview immediately, then swap to the full render.
