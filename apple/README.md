# BestShot for iPhone, iPad and Mac (SwiftUI + Rust core)

A native photo culling and ranking app, fully on-device. It shares its look
(light table to sort, black viewfinder to judge) and its core logic with
[BestShot for Linux](../desktop):

- **Triage**: blast through your **Photos library**. Swipe right to keep, left
  to delete (batched into one system confirmation, then Recently Deleted).
  Tags typed on the start screen go on every photo kept in that run (the same
  tags the monitor shows); Undo takes them off.
  Stars and colour labels sit under the photo: tap a star, or a colour (again
  to take it off); on a keyboard, `1`-`5`, `0`, `6`-`9` as in Folders. Green
  keeps, yellow skips, red marks it for deleting, blue and purple are labels
  only. They're the marks the monitor shows, and Undo takes them back in turn.
  The top bar is **Share** (⇧⌘S: the photo's own file at full quality with its
  metadata, a Live Photo as still and movie, a video as the video) and **⋯**
  (See the whole set `G`, Done `X`, Commands `⌘K`). Sharing decides nothing;
  after a share, "Mark to delete" is one tap under the photo. On a monitor
  ⇧⌘S copies the photo to the clipboard instead, as no share sheet can be
  worked there.
- **Rank**: put your Triage keepers in order, best first. Use **Compare**
  (two photos side by side; pick the better one) or drag photos into place.
  **Save as album** writes the order to a "BestShot · Ranked" album in Photos.
- **Folders** (Mac): cull a folder of files exactly like the Linux app, with
  the same keys, then send rejects to the Trash or a `_Rejected` folder and
  rank the keepers. Decisions and ranking are saved in the folder's
  `.bestshot-cull.json`, **the same file the Linux app uses**, so a folder can
  be culled on either machine. Stars, colour labels and keywords are standard
  XMP (see below), with filters across all of them.
- **Organise**: file photos into Photos albums, from the library or from a
  folder in Files (iCloud Drive, a camera import). A file joins the library
  when it's first filed into an album; the file itself is left alone. On both
  start screens an album to go through is found by typing its name, empty
  albums aren't listed, and ↵ starts.
- **Tools** (iPhone/iPad): join videos with cuts, crossfades or sequential black fades; remove a middle image band with Anti-Crop. They're under Tools in the main menu; in a project, select videos and tap Join Videos, or open a photo and tap Anti-Crop. Sources come from Files, Photos or projects. Exports are local and non-destructive. See [implementation notes](../docs/media-tools-implementation.md) for format, colour and memory limits.
- **Cutting in place**: Anti-Crop edits the photo opened: Cut (↵) takes the
  band out and shows the joined photo, ready for the next cut; ⌘Z / ⇧⌘Z step
  through the cuts, Revert goes back to the original, Export (⌘S) saves it as
  a new photo (Replace original is off unless chosen). Each cut is kept in
  Application Support/Anti-Crop Draft so an app switch or crash loses
  nothing. Multi Crop cuts a scan one print at a time into "Pieces to
  export" (kept in Application Support/Working Copies until exported), with
  the cut sections marked on the scan and left out of Find.
- **Looks** (iPhone, iPad, Mac): print and screen effects stacked as layers
  over a photo (Dither, Halftone, Risograph, Photocopy, Etching, Dot Matrix,
  ASCII, CRT, Glitch, Pixel Sort), previewed live, with presets. Copy, Share
  or Save to Photos makes a new PNG (CRT and Glitch also a looping GIF or
  MP4); "Ink only" exports a transparent, marked `.ink.png` / `.ink.gif`
  that Quire tints to its theme. The effects, settings and defaults come from
  [`docs/looks-spec.json`](../docs/looks-spec.json), shared with Lokai.
  Effects are Core Image Metal kernels (`BestShot/Looks/LookKernels.metal`,
  built with `-fcikernel`); Dither and Pixel Sort run on the CPU.
- **Projects / Compare**: the original web-app ranking over imported copies.
  Tap one to open it; rename or delete it by swiping its row, long-pressing
  it, or from its ⋯ menu. Deleting asks first and never deletes photos: the
  copies move to Files → BestShot → Removed Projects (the Trash on the Mac).

## Requirements

- macOS with **Xcode 15+** (iOS 17 / macOS 14 SDKs).
- **Rust** (https://rustup.rs). The build script adds the Apple targets it needs.
- [XcodeGen](https://github.com/yonatanm/XcodeGen): `brew install xcodegen`

## Build & run

```bash
cd apple
./scripts/build-core.sh     # Rust core -> Frameworks/BestShotCore.xcframework + Swift bindings
xcodegen generate           # BestShot.xcodeproj from project.yml
open BestShot.xcodeproj
```

Pick the **BestShot_macOS** scheme (My Mac) or **BestShot_iOS** (an iPhone /
iPad or the Simulator) and press ⌘R. Re-run `build-core.sh` whenever `core/`
changes.

Debug Mac builds open Folders on a folder at launch with
`BESTSHOT_FOLDER=<path>` (the sandbox still applies, so use a folder under
Pictures), for test runs against fixture folders.

## Tests

```bash
(cd ../core && cargo test)    # the shared logic: scanning, store, culling, ranking
xcodebuild test -project BestShot.xcodeproj -scheme BestShot_macOS -destination 'platform=macOS'
```

`CoreBridgeTests` call the Rust core through the generated bindings
(including reading a `.bestshot-cull.json` exactly as the Linux app writes it);
`ComparisonEngineTests` cover the projects' Compare.

`uitests/run.sh` is the UI walkthrough (not in CI): it opens the main menu and
each place on an iPad (dark landscape and portrait, light, the largest text
size) and an iPhone (dark, light), and saves screenshots and notes (the
sidebar's width, its rows' heights) to `uitests/out/`.

GitHub Actions (`.github/workflows/apple.yml`) runs all of this on a macOS
runner for every push touching `apple/` or `core/`.

## Architecture

| Layer | Where |
|---|---|
| Shared logic (Rust) | `../core/bestshot-core`: folder scanning with Live Photo grouping, `.bestshot-cull.json`, culling, the ranking engine, XMP, the folder catalog and index |
| Swift bindings | `../core/bestshot-ffi` (UniFFI) → `BestShot/Generated/BestShotCore.swift` + `Frameworks/BestShotCore.xcframework` (both generated, not committed) |
| Swift glue | `BestShot/Core/CoreBridge.swift`: the Trash for the sandbox (`FileManager.trashItem`), conveniences |
| Rank | `ViewModels/RankBoard.swift` (pools, saved order, Compare runs), `Views/Rank/*` |
| Folders (Mac) | `ViewModels/FolderCullSession.swift`, `Views/Folder/*` (ImageIO thumbnails, HEIC native) |
| Look | `Utilities/Theme.swift` (tokens shared with `desktop/src/styles.css`), `Views/Design/*` (grease-pencil marks, buttons, contact sheet), `Resources/Fonts` (Archivo, IBM Plex Mono; OFL) |
| Photos library | `Services/PhotoLibraryService.swift`, Triage / Organise |
| Monitor (iOS) | `Monitor/*`: `MonitorDesk` (state), `MonitorKeymap` (keys and hint bar), `MonitorDisplay` (the external-display scene, lock, idle), `PhotoMarks` |
| Projects | SwiftData models + `Services/*`, the original port of the web app |

### Keys (Mac and iPad keyboards)

Folders: `→`/`P` keep · `←`/`X` reject · `↓`/`Space` next · `↑` previous ·
`⌫`/`⌘Z` undo · `U` clear · `N` next unreviewed · `Z` zoom · `G` grid ·
`I` info · `R` rank · `K` keywords · `1`-`5` stars · `0` clear stars ·
`6` red · `7` yellow · `8` green · `9` blue (again to clear) · `⌘⌫` Trash all
red. Marks work in the loupe and the grid; in the grid the arrows move and
`Return` opens the photo. Colour keys stay on the photo, so a second press can
clear it; `→` and `←` set green and red and move on.

Multi Crop: `↵` cuts out the selected box and selects the next suggestion ·
`⇧↵` cuts all remaining · `Tab` next box · `⌘Z` puts a cut back · `⌘S`
exports the pieces. Cut sections stay marked on the scan and Find leaves
them out. `⌥↵` makes all and saves in one step.

Anti-Crop: `↵` cut · `⌘Z` / `⇧⌘Z` undo and redo a cut · `⌘S` export.

Looks: `Tab` / `⇧Tab` layer · `⌥↑` `⌥↓` move it · `↑` `↓` setting · `←` `→`
change it (`⇧` ×10) · `1`-`9`, `0` add an effect · `e` layer on or off · `r`
reset it · `⌫` remove it · `-` `=` opacity · `p` / `⇧P` preset · `i` ink only ·
`\` before (hold) · `⌘C` copy · `↵` / `⌘S` save to Photos · `⌘Z` / `⇧⌘Z`.

Compare: `←`/`1` left · `→`/`2` right · `Space` skip · `⌫` undo · `Esc` save
and exit.

The app opens on its main menu (Triage, Organise, Rank, All Media,
Projects). `Esc` on iPhone and iPad always leads back there: each press lets go
of a field (keeping its text), closes what's on top, then steps back. Nothing is
lost on the way: a Triage session with photos marked for deletion waits behind
Resume Triage, a project's Compare goes to its Proposed Ranking and Esc there
applies it, a tag being typed in the viewer is added, and New Project and
Settings keep what's typed for next time. On an external monitor Esc steps
back the same way, through Triage's start to the monitor's own main menu.

### Metadata

Folders metadata is standard XMP, readable by Bridge, Lightroom, darktable and
exiftool. BestShot reads `xmp:Rating`, `xmp:Label`, `dc:subject` and, as a
fallback, `photoshop:LabelColor`.

- **Sidecars**: `IMG_1.xmp`, or `IMG_1.jpg.xmp` if that's what exists or if a
  raw file already owns `IMG_1.xmp`. Edits are splices, so every other byte
  (Camera Raw settings included) is preserved. If a sidecar exists it wins over
  embedded XMP; a new one starts with a copy of any embedded fields.
- **Embedded XMP** is read from JPEG, TIFF, DNG and PNG. Originals are only
  written if **Settings → Also write into JPEGs** is on.
- **Failures**: a file that can't be parsed, or a read-only sidecar, isn't
  written, and the app says so.
- **Green and red**: green is Keep and red is Reject, written to both the XMP
  and `.bestshot-cull.json`. A label in the XMP beats a saved decision; a saved
  decision with no label shows as an implied colour and writes no XMP.
- **`.bestshot-index.json`** in each folder is a cache of the XMP, keyed on file
  size and modification time, so reopening parses only what changed. Delete it
  freely.
- **Label names**: Settings holds the text written for each colour and the
  mapping from text found in files, in `labels.json` in Application Support.
  **Import from Bridge** lists a folder's label values, read-only, to map them.
  Only the plain colour words are recognised until then, because Bridge's
  names are configurable and red means bin.
