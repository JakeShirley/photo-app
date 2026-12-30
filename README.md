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
| Grid & viewer | ⌘D or click the heart | Add to or remove from Favorites |
| Grid & viewer | Delete or ⌘⌫ | Move to Trash |
| Grid & viewer | ⌘Z | Undo last Move to Trash |
| Viewer | ← → ↑ ↓ / Space / trackpad swipe / scroll | Previous / next |
| Viewer | Home / End | First / last |
| Viewer | F, ⌃⌘F | Toggle full screen |
| Viewer | ⌘C | Copy Photo (File → Copy Photo or Edit → Copy). Paste the original file in Finder or the full image in an editor. |
| Viewer | Pinch, ⌘= / ⌘−, ⌘/⌥ + scroll | Zoom in / out (at the pointer) |
| Viewer | Double-click, two-finger double-tap | Toggle fit ↔ zoomed in at that spot |
| Viewer | ⌘0 / ⌘9 | Actual size / zoom to fit |
| Viewer (zoomed) | Drag or scroll | Pan |
| Viewer | I | Toggle the control bar |
| Viewer | L, ⌘L, or the ⓘ✦ Identify button | Look Up: identify things in the photo |
| Viewer | Esc | Zoom to fit, then exit full screen, then close viewer |
| Anywhere | ⇧⌘R | Show in Finder |
| Anywhere | ⌥⌘P or the sidebar's pano button | Enter / leave Panorama Stitching |

## Viewer controls

Moving the mouse shows a small control bar (back to grid, previous/next, filename and position, favorite, identify, trash, full screen). It fades out after a few seconds.

## Favorites

Click the heart beside a filename in the grid or in the viewer’s control bar. A filled heart marks a favorite. **⌘D** adds all selected photos to Favorites, or removes them if they’re already all favorites.

Select **Favorites** at the top of the sidebar to browse favorites from all folders together. Removing a heart takes the photo out of this view without deleting the file. Favorites are saved locally by file path, so moving or renaming a photo won’t carry its heart with it. Unavailable files are hidden; press **⌘R** to refresh after reconnecting a drive.

## Identify (Gemini)

Press **L** (or the ⓘ✦ **Identify** button) in the viewer to identify the current photo; it turns off when you move to another photo. The photo is sent to Google Gemini (`gemini-4-hydrogen` on the free tier, falling back to `gemini-3.8-flash` and `gemini-3.5-flash-lite` when it is overloaded), which names its subjects as specifically as it can (e.g. *Red-tailed Hawk*, *Buteo jamaicensis*). A small bubble appears on each subject; click it for the name, a short description and a web-search link. Bubbles follow zoom and pan.

- **API key:** the first time you press Identify you'll be asked for a key (free at [aistudio.google.com/apikey](https://aistudio.google.com/apikey)). It's stored in the Keychain; change or remove it via *Photo App → Gemini API Key…*.
- **Privacy:** a 1536px JPEG copy is sent only when you press Identify, and results are kept in memory for the session only. On Gemini's free tier Google may use what you send to improve its products.
- **No key?** Cancel the prompt to use Apple Visual Look Up instead.

## Panoramas

Panorama stitching has its own mode, separate from browsing. Press ⌥⌘P (**View → Panorama Stitching**) or click the **pano** button at the bottom of the sidebar, which shows how many panoramas were found in the folder. The browser is replaced by a list of the detected sweeps, each showing its frames in shooting order with a **Stitch** button. Click a frame to leave it out (click again to bring it back). Press **Done** (or Esc, or ⌥⌘P) to go back to browsing.

A sweep is a run of three or more photos, panned in one direction, shot moments apart (¼ s – 30 s) with the same camera, lens and size, where each frame overlaps the next with a clear sideways (or up/down) shift. Bursts and near-duplicates aren't flagged. To stitch frames that weren't detected, select two or more photos in the browser before entering the mode; they're listed first as **Selected Photos**.

The panorama is saved next to the originals as *&lt;first frame&gt; Panorama.jpg*, with the first frame's date, camera and GPS. Its row then offers a **Show** button that returns to the browser with the new panorama selected.

Stitching projects the frames onto a cylinder using the EXIF 35mm-equivalent focal length, aligns neighbours, evens out exposure differences, blends the seams and crops to a clean rectangle. It handles single-row sweeps in either direction. Hold the camera level and rotate it in place for the best results; multi-row grids and strong parallax aren't supported.

## Auto-refresh

The open folder is watched. Photos added or removed outside the app show up immediately, without losing your selection or place. Files still being copied appear once they finish.

## Performance notes

- Thumbnails use the embedded preview when it's big enough (instant for RAW), decoded in parallel and cached.
- The viewer decodes at screen resolution, not full sensor resolution, and prefetches the next 4 photos in your direction of travel.
- Zooming past screen resolution decodes the full-resolution image on demand.
- RAW files show their embedded JPEG preview immediately, then swap to the full render.
