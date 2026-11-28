# Photo App

A fast native macOS (14+) photo culler: add folders, skim thumbnails, view full screen, and move rejects to the Trash.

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
| Grid | ⌘= / ⌘− | Thumbnail size |
| Grid & viewer | Delete or ⌘⌫ | Move to Trash |
| Grid & viewer | ⌘Z | Undo last Move to Trash |
| Viewer | ← → ↑ ↓ / Space / trackpad swipe / scroll | Previous / next |
| Viewer | Home / End | First / last |
| Viewer | F, ⌃⌘F | Toggle full screen |
| Viewer | Pinch, ⌘= / ⌘−, ⌘/⌥ + scroll | Zoom in / out (at the pointer) |
| Viewer | Double-click, two-finger double-tap | Toggle fit ↔ zoomed in at that spot |
| Viewer | ⌘0 / ⌘9 | Actual size / zoom to fit |
| Viewer (zoomed) | Drag or scroll | Pan |
| Viewer | I | Toggle the control bar |
| Viewer | L, ⌘L, or the ⓘ✦ Identify button | Look Up: identify things in the photo |
| Viewer | Esc | Zoom to fit, then exit full screen, then close viewer |
| Anywhere | ⇧⌘R | Show in Finder |

## Viewer controls

Moving the mouse shows a small control bar (back to grid, previous/next, filename and position, trash, full screen). It fades out after a few seconds.

## Look Up

Press **L** (or the ⓘ✦ **Identify** button) in the viewer to label the photo, Google Lens style. Each detected object gets a box with a label (e.g. *Raptor*, *Hummingbird*, *Dog*), and a panel lists the objects plus overall scene labels with confidence. Text in photos becomes selectable.

Everything runs **on-device** with Apple's Vision framework: salient-object detection, then each object is cropped and classified, plus people and animal detectors. Nothing is saved.

**Optional: Apple Visual Look Up.** The Identify panel has an *Apple Visual Look Up* switch (off by default). When on, info about the photo is sent to Apple, and a ✦ badge appears on recognized subjects; clicking it shows Apple's identification (e.g. *Red-tailed Hawk*), the same as in Photos or Preview. Apple only shows these results in its own popup; there's no public API to read them into the app's labels.

## Auto-refresh

The open folder is watched. Photos added or removed outside the app show up immediately, without losing your selection or place. Files still being copied appear once they finish.

## Performance notes

- Thumbnails use the embedded preview when it's big enough (instant for RAW), decoded in parallel and cached.
- The viewer decodes at screen resolution, not full sensor resolution, and prefetches the next 4 photos in your direction of travel.
- Zooming past screen resolution decodes the full-resolution image on demand.
- RAW files show their embedded JPEG preview immediately, then swap to the full render.
