# Changelog

What's changed in BestShot, newest first, in plain English. The same text goes
in the GitHub release and the App Store's "What's New", and the newest entry
shows once on the device after an update.

## Unreleased — Share from Triage (19 December 2026)

### Triage
- Share the photo in front of you (⇧⌘S): the photo itself at full quality,
  with its place and camera details, as Photos shares it. A Live Photo goes
  as Live where the app you share to takes it, a video as the video.
- Sharing changes nothing in Triage. Once it's shared, "Mark to delete" sits
  under the photo for one tap, if you want it gone; it's never done for you,
  and Undo takes it back.
- The top bar is now Share and ⋯. The ⋯ menu holds See the whole set (G),
  Done (X) and Commands (⌘K), with their keys shown when a keyboard is
  connected.
- On a monitor, ⇧⌘S copies the photo, to paste into any app.

## Unreleased — Looks (6 December 2026)

### Looks (iPhone, iPad, Mac)
- A new tool under Tools: give a photo a printed or on-screen look. Ten
  effects: Dither, Halftone, Risograph, Photocopy, Etching, Dot Matrix,
  ASCII, CRT, Glitch and Pixel Sort, each with a few settings and its own
  ink and paper colours.
- Stack them: add layers, turn them on and off, move them up and down,
  remove them, and set how strongly each shows. The preview changes as the
  sliders move. Undo and Redo (⌘Z, ⇧⌘Z) step back through every change.
- Presets: eight to start with (Zine, Riso poster, Terminal, Game Boy,
  Engraving, VHS, Sorted, Lamp sign), and your own saved by name. Copy a
  preset as text to use it in Lokai, which has the same effects.
- Copy (⌘C), Share, or Save to Photos (↵) as a new full-size PNG. The
  original is never changed.
- CRT and Glitch move: save, copy or share a one-second looping GIF, or
  save an MP4.
- Ink only (follows the theme), for two-colour looks: the paper becomes
  see-through, and Quire draws the ink in its text colour, so a picture
  swaps with light and dark.
- Keys: Tab picks the next layer, ↑ ↓ the setting and ← → change it, 1–0
  add an effect, E turns a layer on or off, P steps through presets, \
  shows the photo before. It works on the monitor too.
- Open a project photo in Looks from the viewer.

## Unreleased — Cut in place (24 November 2026)

### Anti-Crop
- The photo you open is the one you're editing. Choose the band to take out
  and press Cut (↵): the band goes, the rest is joined, and the new photo is
  shown straight away, ready for the next cut. Cut as many times as you like.
- Undo and Redo (⌘Z, ⇧⌘Z) step through the cuts; Revert goes back to the
  original.
- Export (⌘S) saves the photo as it is now to Photos as a new photo. The
  original is only changed if you turn on "Replace original on Export" (for
  a Photos photo that's an edit Photos can revert).
- Cuts not yet exported survive switching apps or a crash: open Anti-Crop
  again to carry on where you left off, or start fresh. Opening another
  photo with cuts not exported asks first: Export, Discard or Cancel.

### Multi Crop: one print at a time
- On a scan of several prints, pick or draw a box and press Cut Out (↵): that
  print joins the "Pieces to export" strip, and on the scan it's dimmed,
  hatched and numbered. The next suggestion is selected, ready to adjust and
  cut. Find never suggests a section that's been cut, and looks again at
  what's left once the suggestions run out.
- Cut All (⇧↵) cuts every remaining box at once. Tab picks the next box.
- ⌘Z puts the last cut back on the scan and takes its piece out of the strip.
  Tap a cut section to find its piece.
- Export All or Export the selected pieces (⌘S) to Photos (or Files), a
  folder on the Mac, or beside the scan in Folders, in the order they were
  cut; Remove drops one, with Bring Back. Pieces not yet exported are kept on
  the device until then; ones left for 7 days are cleared at launch.
- The scan keeps its progress: open it again and the cut sections are still
  marked. Start Again clears the marks.
- Make All and Save (⌥↵) is still there for the old one step.

## Unreleased — Multi Crop and Glue extras (20 November 2026)

### Multi Crop
- A strip under the image shows each photo as it will be saved: straightened,
  trimmed and turned, in the order it will be numbered. Tap one to leave it
  out (or press Space on the focused box); tap again to put it back. `v`
  hides or shows the strip.
- Boxes snap to the image's edges and to each other's edges and sizes while
  you drag, so a contact sheet's boxes come out the same size. Hold ⌥ on the
  Mac to place freely.
- Press `#`, then the boxes in the order you want them numbered. Esc stops
  early; the rest keep their order after the ones you picked.
- A magnifier appears beside a corner while you drag it.

### Glue
- Drag a seam to move it within the overlap.
- Hold `\` (or the before icon) to see the photos simply butted together,
  with none of your settings, then let go to see your version again.
- Each join can have its own fade: focus a photo and use "This join" (or
  ⌥[ and ⌥]); the link icon puts it back to the shared fade.

### Monitor Mode
- Glue and Multi Crop show on the monitor when one is open on the phone or
  iPad, with their keys in the hint bar, and the keyboard drives the editor.
  While renumbering on the monitor, press 1–9 for the boxes.

## Multi Crop and Glue (19 November 2026)

### Multi Crop (iPhone, iPad, Mac)
- Pull several photos out of one image: a scanned page of prints, a contact
  sheet, a screenshot. It finds the photos when it opens; drag to draw more,
  move, resize, straighten (the handle above a box, or `[` and `]`), or switch
  a box to four corners (`p`) for a print shot at an angle.
- Turn any box a quarter before saving: the rotate icons, or `r` and `⇧R`.
- **Use last crop** (`l`) puts the previous image's boxes on this one, so a
  run of same-layout scans takes one key each.
- Makes `Scan_004-1.jpg`, `-2`… beside the source in Folders (⌥⌘C on the Mac),
  or ready for Save to Photos and Share. Straight boxes are exact copies of
  the original pixels.

### Glue (iPhone, iPad, Mac)
- Glue 2 to 10 photos into one: side by side, stacked, in a grid, or placed
  freely ("jagged") on a background colour or a blurred fill made from the
  photos.
- A gap or an overlap between photos, with a straight edge or a soft fade at
  the seam. Slide a photo across the join to line up a horizon, or let
  **Line up** find the overlap for you.
- Zoom the canvas freely: pinch, ⌘+ and ⌘−, ⌘0 to fit.
- In Folders, ⌘-click photos in the grid and press ⌥⌘G; the new photo,
  `IMG_0012-glued.jpg`, appears beside the first one.

### Both
- New files are new: they carry the date, camera, location and keywords of
  their source, but no stars or colour label. Saved as JPEG unless you choose
  HEIC, PNG or TIFF in the ⋯ menu.
- Originals are never changed. Undo after making files puts them in the Trash.
