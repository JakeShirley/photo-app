# Photo App

A fast native macOS (14+) photo and video culler: add folders, skim thumbnails, view full screen, and move rejects to the Trash.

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
| Viewer | ← → ↑ ↓ / trackpad swipe / scroll | Previous / next |
| Photo | Space | Next item |
| Video | Space | Play / pause, or replay after the end |
| Viewer | Home / End | First / last |
| Viewer | F, ⌃⌘F | Toggle full screen |
| Viewer | ⌘C | Copy the original photo or video file for Finder. Photos also paste as full-size images in editors. |
| Photo | Pinch, ⌘= / ⌘−, ⌘/⌥ + scroll | Zoom in / out (at the pointer) |
| Photo | Double-click, two-finger double-tap | Toggle fit ↔ zoomed in at that spot |
| Photo | ⌘0 / ⌘9 | Actual size / zoom to fit |
| Photo (zoomed) | Drag or scroll | Pan |
| Viewer | I | Toggle the control bar |
| Photo | L, ⌘L, or the ⓘ✦ Identify button | Look Up: identify things in the photo |
| Viewer | Esc | Zoom to fit, then exit full screen, then close viewer |
| Anywhere | ⇧⌘R | Show in Finder |
| Anywhere | ⌥⌘P or the sidebar's pano button | Enter / leave Panorama Stitching |

## Viewer controls

Moving the mouse shows a small control bar (back to grid, previous/next, filename and position, favorite, identify, trash, full screen). It fades out after a few seconds.

## Favorites

Click the heart beside a filename in the grid or in the viewer’s control bar. A filled heart marks a favorite. **⌘D** adds all selected photos and videos to Favorites, or removes them if they’re already all favorites.

Select **Favorites** at the top of the sidebar to browse favorites from all folders together. Removing a heart takes the item out of this view without deleting the file. Favorites are saved locally by file path, so moving or renaming a file won’t carry its heart with it. Unavailable files are hidden; press **⌘R** to refresh after reconnecting a drive.

Photos and videos share one timeline, oldest first, using the camera's capture time or the file date when unavailable. Ties are sorted by filename.

Videos have a play badge in the grid and start playing when opened. Use the playback controls at the bottom to scrub, adjust volume or change **Playback Speed**. The navigation bar moves to the top. Leaving the video stops playback.

High-frame-rate videos use the same native player controls as other videos. The middle 60% plays in slow motion by default (0.25× for 120 fps, 0.125× for 240 fps). Turn off **Play Slo-mo** in the player's action menu to watch the whole clip at normal speed.

Choose **Edit Slo-mo…** in that menu to temporarily replace the playback bar with a marker editor. Drag the yellow markers to set where slow motion starts and ends, or click elsewhere on the timeline to seek. Use Tab or Shift-Tab to focus a marker or the playhead, then the arrow keys to adjust it by 1% of the clip. **Done** (Return) keeps the range for this clip until you quit. **Cancel** (Esc) discards the changes. Movies that specify full-speed playback or already contain timing edits keep their own timing. The original file is never changed.

The browser includes MP4, MOV, M4V, MTS, M2TS, MPG, MPEG, AVI and 3GP files. Playback depends on macOS support for the codecs in each file, including H.264 and HEVC. Only still photos are used for panorama stitching.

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

The open folder is watched. Photos and videos added or removed outside the app show up immediately, without losing your selection or place. Files still being copied appear once they finish.

## Performance notes

- Thumbnails use the embedded preview when it's big enough (instant for RAW), decoded in parallel and cached.
- The viewer decodes at screen resolution, not full sensor resolution, and prefetches the next 4 photos in your direction of travel.
- Zooming past screen resolution decodes the full-resolution image on demand.
- RAW files show their embedded JPEG preview immediately, then swap to the full render.
