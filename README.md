# Notes

A tablet-first note-taking app in Flutter (Android first; iOS builds on a Mac).

## What it does

**Your library**
- Folders inside folders (for example Semester 1 > Biology). Rename, recolor, move or delete them; deleting a folder never deletes the notebooks inside, they move up a level.
- All notebooks, Favorites and Recent views, plus search.
- Each notebook menu: cover and paper, rename, favorite, move to folder, duplicate, delete.

**Notebook designs**
- Covers: 10 colors and 5 styles (plain, stripes, dots, linen, grid). A notebook made from a PDF can use its first page as the cover.
- 16 page layouts in four groups:
  - Paper: blank, lined, narrow lined, grid, dot grid, graph with axes
  - Note layouts: Cornell notes, two columns, revision sheet, flashcards
  - Planners: to-do list, daily planner, weekly planner
  - Creative: storyboard, mind map, music staff
- Paper colors (white, cream, cool gray, soft green), portrait or landscape.
- Each page can use its own layout (page menu > Change layout), and "New page with layout" adds one in any style.

**PDFs and worksheets**
- "Import PDF" on the library screen turns a PDF into a new notebook, one writable page per PDF page.
- Inside a notebook, the + menu adds PDF pages, a photo of a worksheet, a picture from the gallery, or a blank page in any template.
- Pages scroll continuously with momentum, and only nearby pages are drawn, so long PDFs stay smooth.

**Writing**
- Pen with pressure, highlighter (sits under the ink), eraser (the stylus eraser end works too).
- Lasso to move, resize (drag the corner handle), recolor, copy, cut, paste, duplicate, delete, move to another page, or turn into a link to another page or notebook.
- Pen presets ("Save this pen") and a custom colour picker (HSV square, hue strip, hex code) for pen and highlighter.
- Shape snapping: draw a line, circle, rectangle or triangle and hold for half a second to straighten it.
- Ruler: drag to move, two fingers to rotate, double-tap to reset; the pen follows its edge.
- Revision tape: cover any part of a page, tap to peek, Show all / Hide all. Long-press removes a tape.
- Laser pointer for presenting (fades away), stickers (emoji and labels) and free pictures you can lasso and resize.
- Zoom writing window: write big in a strip at the bottom, it lands small on the page and moves along as you go.
- The pen toolbar can be dragged anywhere by its grip, and collapses into a small floating ball with just the pen and eraser. Drag the ball wherever you like; it stays there next time.
- Keyboard text: pick the keyboard tool and tap anywhere.
- Undo/redo for everything, including adding, deleting and moving pages.
- Two-finger scroll and pinch zoom. The hand button turns on stylus-only mode, so your palm never draws and one finger scrolls.
- "More space" adds room at the bottom of a page.

**Look**
- Light, dark or automatic (follows the tablet) appearance, switched at the bottom of the library sidebar. Pages keep their paper colour in dark mode.
- Plus Jakarta Sans typeface (SIL OFL, bundled in assets/fonts/jakarta), soft shadows, and gentle motion: cards fade in, tiles press down, screens cross-fade.
- One icon set across the app (Material Symbols Rounded, Apache 2.0, in assets/fonts/symbols; rebuild with tool/icons/build_icons.py after editing tool/icons/icons.txt).
- Drawn pen-tool icons: the pen nib and highlighter tip show the colour you are using.
- App icon: a notebook and pen. Regenerate every size with `python3 tool/make_icon.py .` (needs Pillow).

**Pages and study**
- Page sidebar: thumbnails, drag to reorder, duplicate, delete, bookmark and name pages. Tabs for Bookmarks, an Outline of named pages, and Search.
- Flashcard review with spaced repetition: write on a Flashcards page (question on top, answer below) or cover answers with revision tape, then tap Study. Again / Hard / Good / Easy sets when each card comes back.
- Record audio while you write; tap any ink later to hear what was said at that moment.
- Handwriting search: your writing is read on the device (Google ML Kit, free, the model downloads once) so library and notebook search find words you wrote.
- Split screen: two notebooks side by side, drag the divider.
- Custom templates: add any PDF page or picture as a page layout.

**Export and backup**
- Share or save a notebook (or one page) as a PDF, with or without revision tape.
- Backup & restore in the library sidebar: one zip of all notebooks, folders and templates. Save it to Google Drive or Files from the save dialog, share it, or restore from it. Android's own backup also includes the app's notes.

**Round 2**
- Pens: ballpoint, fountain (thick and thin) and pencil, plus ink smoothing (off, light, strong). Change the pen type, colour or thickness of ink you already wrote with the lasso.
- Text boxes: size, bold, bullet points, rotation. Lasso handwriting and turn it into typed text, translate or look up a word, or snip it as a picture.
- Library: trash with undo (emptied after 30 days), tags, PIN or fingerprint lock, exam countdown (added to Google Calendar).
- Study timer (focus blocks, minutes logged per notebook), tickable to-do boxes, washi tape, charcoal and navy paper, whiteboard notebooks with a minimap, document scanner, a home-screen Quick note widget, two-page and book views, all pages at a glance, room-to-write (pushes content down), hold a link to remove it.

**Lenovo tablet tuning**
- Runs at the panel's full refresh rate (90-144 Hz on Tab P11 Pro / P12 / Extreme) and asks Android for unbuffered pen input (lower ink latency).
- Palm rejection: the first time the pen touches the screen, fingers switch to scroll and zoom only (change it with the hand button). Touches while the pen is near the glass are ignored.
- Hold the pen's side button to erase.
- Drawing repaints only the ink overlay, and finished strokes are cached, so long pages stay smooth. PDF pages are decoded at screen size with a capped memory cache.
- In portrait (800 dp wide) the toolbar splits into two rows.

**PDFs from Claude**
Claude can drop PDFs into a Google Drive folder called "Notes Inbox". On the tablet, tap "PDFs from Claude" in the library sidebar, open the PDF in Drive, then Open with > Notes. It lands in the Inbox folder. Sharing any PDF to Notes (Files, Gmail, Chrome) works the same way.

Everything saves on the device automatically.

## Claude (AI)

The sparkle button in a notebook opens the Ask Claude bar. Type a request ("give me more space under question 2") or tap a chip: Summarise, Flashcards, Quiz me, Practice questions, More space. Select ink with the lasso, then use the "More" menu for Explain, Check my work, Solve with steps, Make typed math, and Neaten handwriting.

Setup (once):
1. Make an account at console.anthropic.com (a separate account from claude.ai).
2. Billing: add prepaid credit (the API does not run on a claude.ai subscription).
3. Settings > Limits: set a monthly spend limit of $5.
4. Settings > API Keys: create a key and copy it (it starts with sk-ant-).
5. In Notes: sidebar > Claude, paste the key, tap Save key.

The key is kept in Android's encrypted storage on the tablet only. The app also keeps its own monthly limit (default $5, set in the same screen) and refuses a request that could go over it. Model: Claude Opus 5.5 ($4 per million tokens in, $20 out); a typical action costs about one to three cents.

## Run it on an Android tablet
1. Install Flutter (https://docs.flutter.dev/get-started/install, choose Android) and Android Studio.
2. On the tablet: Settings > About tablet > tap "Build number" 7 times, then turn on USB debugging in Developer options. Plug it in.
3. In this folder:
   ```
   flutter pub get
   flutter run
   ```
   To get an installable APK instead: `flutter build apk --release --split-per-abi` (smaller; install the arm64-v8a one on a Lenovo tab) (it ends up in `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`).

## Updates (no computer needed)
1. The code lives in a private GitHub repo. Every push to `main` runs `.github/workflows/release.yml`: tests, then a signed APK published as a GitHub release (Notes 1.0.N).
2. On the tablet, install Obtainium (free, from its GitHub releases page or F-Droid). Add the repo once, with a read-only GitHub token so it can see a private repo. In Notes, the Updates entry in the sidebar opens Obtainium on the repo.
3. From then on Obtainium notices each new release and installs it with one tap. Your notes stay, because every build is signed with the same key.

The signing key is in `android/signing/` (the repo is private; anyone with access to it could sign builds as this app). Repository secrets `KEYSTORE_BASE64` and `KEYSTORE_PASSWORD`, if added, take priority. Losing it means the next build can't install over the old one, so keep the backup copy.

## iPad (optional, needs your Mac)
Install Xcode, open this folder in a terminal, plug in the iPad and run `flutter run`.

## Checks
`flutter analyze` is clean and `flutter test` covers drawing, lasso, undo, typing, saving, page scrolling, the library, the design screen, shape snapping, revision tape, flashcards, handwriting search, PDF export, backup/restore and audio. Preview screenshots: `flutter test --update-goldens preview/screens_test.dart` (written to preview/out/).

Not yet tried on a real device: the microphone, ML Kit (handwriting, translation, scanner), PDF rendering, fingerprint unlock, the Quick note widget, share/open-with intents, the refresh-rate and pen-latency code. These only run on a phone or tablet.
