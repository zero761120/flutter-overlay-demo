# flutter-overlay-demo

[繁體中文](README.md) · **English**

A Flutter spike for an Android floating ball (AssistiveTouch-like). Personal use, not a product.

The ball is draggable and snaps to the nearest edge on release (toggleable); while dragging, an X
appears at the bottom — drop the ball on it (or fling it there) to close the whole app. Tapping
the ball opens a menu with:
set tap target, start/stop auto tap (300ms interval), screenshot, **solve MeowDoku / Find Bombs** (MeowDoku and Find Bombs, which
has the same rules; picked by the app in front, with a Fill button that taps the answer in), **record a
flow**, clear recordings, back to app. Whatever the overlay does is reported back to the host app
and listed
there. Theme and locale follow the system (light/dark, Chinese/English); colors follow a blue
theme reused from another project.

**Android only** — iOS has no public API for drawing on top of other apps.

## Two independent permissions

| Permission | Used for | How it is granted |
|---|---|---|
| `SYSTEM_ALERT_WINDOW` | the overlay window itself | system settings page, **no runtime dialog** |
| Accessibility service | taps / screenshots / recording | Settings → Accessibility, manually |

## Build

```bash
fvm flutter pub get
fvm flutter build apk --debug
```

## Device test scripts (`tools/device-test/`)

Most of what this app does only shows up on a real device (overlay windows, accessibility,
recents), so the regression tests are a set of scripts that drive the device over adb and print
PASS / FAIL per case.

| Script | What it checks |
|---|---|
| `drag_cases.sh` | Sticking to the X, unsticking and snapping (unstick), snapping on release (snap), flinging to the far edge (escape), dropping on the X (drop), flinging at the X (fling). `--record <dir>` records one video per case |
| `permission_flow.sh` | Revoke the overlay permission → once the settings page is up, grant it back with `appops` (same as flipping the switch) → Back: the overlay must appear on its own |
| `reopen_reset.sh` | Close and reopen while the solution card / picker mode is up: it must come back as the ball, and tapping the ball must open the panel |
| `back_to_app_recents.sh` | Mixing "back to app" and the launcher icon must not leave an extra card in recents |
| `track_ball.py` | Tracks the ball frame by frame in a recording (position and per-frame step), to judge how smooth an animation is |
| `count_blue.py` | Counts the ball's blue pixels in a region of a screenshot (`reopen_reset.sh` uses it to tell what is drawn) |

Prerequisites and limits:

- A device connected, screen on and unlocked; with several devices attached, set `ANDROID_SERIAL`
  first. Needs `adb`, `ffmpeg` and `python3`
- A debuggable debug build on the phone: closing the overlay and resetting state both use `run-as`
- The accessibility service doesn't have to be enabled: without it, "Solve" in `reopen_reset.sh`
  shows an error card, which is still the card state being tested
- **All coordinates were measured on the reference device** (Sony XQ-DQ72, 1096×2560, default
  display size and font scale). `common.sh` checks the screen size, any resolution or display-size
  override, and the font scale, and stops on a mismatch rather than tapping the wrong thing. On
  another phone, re-measure more than the constants in `common.sh` and at the top of each script:
  the drag paths and ranges in `move_ball_left` (`common.sh`) and inside each `drag_cases.sh` case,
  the scroll in `back_to_app_recents.sh` and `y_min` in `track_ball.py` too
- Every script starts by closing the overlay and killing the app's process, so settings that live
  only in memory (the snap toggle, the auto-tap target) are back at their defaults. As long as adb
  is still connected, whether it passes or stops halfway, it never leaves the expanded panel, a
  card or a held-down touch on the phone; stopping halfway through `--record` also stops the
  recording and deletes the temporary file on the phone. After a successful run the ball itself
  (and its persistent notification) usually stays up; a run that ends with drop or fling has
  already closed it
- drop, fling and `back_to_app_recents.sh` close the app or remove its card; `permission_flow.sh`
  revokes the overlay permission for a moment and restores the previous value at the end (if the
  restore fails, it prints the command to run by hand and exits with a failure)
- The "back to app" button that `back_to_app_recents.sh` taps sits next to "clear recordings", which
  deletes without asking, so the script backs up the recordings first and puts back any that are
  missing at the end. If they can't be put back, or the device is gone, the backup stays on the
  computer, its path is printed, and the script exits with a failure
- For drop and fling, "the app was closed" means the overlay is gone, the process changed, and no
  card is left in recents: the app closing itself removes its card, while ending the process leaves
  it there (measured with `kill -9`). Java crashes are caught separately from the crash log

To show a fix really works: run the test on the build before the fix and see it FAIL, then on the
fixed build and see it PASS — that proves the test actually reaches what is being fixed. For
something whose timing is hard to hit (e.g. grabbing the ball during the ~200ms it flies into the
X), a temporary test build with a slowed-down spring keeps the state around long enough to act on
it; always change it back afterwards.

**Driving the device over adb**: start drags at least 42dp from the screen edge (see the back gesture
under "Known issues"). Also, `adb shell input motionevent` sends nothing while "holding still",
unlike a real finger that keeps reporting tiny moves, and AOSP's "don't stick when moving sideways
too fast" rule is only re-evaluated on the next move event — so "drag into the X and release" can
fail spuriously. Add one small move after the pause.

Other traps hit along the way:

- With the screen off, `adb shell input` taps are all silently ignored, with no error. Check first
  that `dumpsys power` says `mWakefulness=Awake` and `dumpsys window` says
  `isKeyguardShowing=false`
- If the ball is not where expected, tapping by coordinates lands on the app or home screen
  underneath. Before each tap, check the overlay window's position and size with
  `dumpsys window windows`
- Picker mode covers the whole screen, so the host app's "close overlay" button cannot be reached.
  To simulate closing, stop the service as the button does:
  `adb shell run-as com.louis.overlay_demo am stopservice --user 0 -n
  com.louis.overlay_demo/flutter.overlay.window.flutter_overlay_window.OverlayService`.
  Don't send `onStartCommand`'s `IsCloseWindow` instead: if the service has already stopped, it
  starts it again, and with no window the service never stops itself, so the persistent
  notification stays up
- To simulate opening the app from the launcher icon, use `am start -a android.intent.action.MAIN
  -c android.intent.category.LAUNCHER -f 0x10200000 -n <component>`. A bare `am start -n` sends a
  different intent and leaves an extra card in recents. To simulate swiping a card away, use
  `am stack remove <taskId>`
- `input motionevent` accepts fractional coordinates, which is how sub-pixel dragging can be tested

## Drag to X to close

The feel follows the system's notification bubbles (AOSP WM Shell's `DismissView` +
`MagnetizedObject`):

- When a drag starts, an X fades in at the bottom centre (white ring, transparent inside)
- Once the finger is within 64dp of it, the ball springs into the centre carrying the finger's
  velocity, with a haptic tick, and the ring widens around it; leaving that radius springs the
  ball back to the finger
- Release on the X, or fling towards it (fast enough downwards, with the line of the fling
  crossing the X's row inside a band three X-widths wide centred on it): the ball shrinks away,
  then the overlay, its foreground
  notification and the host app (removed from recents too) are closed and the process ends. A
  recording in progress is saved first
- Released anywhere else (if snapping is on): the ball springs to the nearest edge, or to the far
  one if flung there fast enough

Springs and thresholds are taken from AOSP (android13): stick-in stiffness 1500 / critically
damped, spring-to-finger 12000 / 0.85, edge snap 700 / 0.85. AOSP's velocity thresholds are in
px/s; here they are converted to dp/s at the test device's density.

The accessibility service is **not** turned off (it would have to be re-enabled in Settings next
time). As long as it stays enabled, the system immediately brings up a new process to bind it:
that process has no Flutter engine and ignores every event while nobody is listening (see the
fixes below) — measured at about 28MB PSS.

The system caps non-touchable overlays at 0.8 opacity, so the X's white reads slightly grey.

## Recording a flow

Subscribes to accessibility events, records what the user does in other apps, and writes it to
JSON. The point is to turn "what can actually be scraped" from guesswork into something you can
look at — how much an app exposes **depends entirely on how that app was written** (whether it
sets ids or `contentDescription`, standard widgets vs. custom drawing; a Flutter app exposes only
its Semantics tree, WebView content only if enabled). There is no spec to consult, so one
recording beats ten articles.

Use it: panel → "Record a flow" (the panel collapses) → operate the target app → come back and
stop, or just close the overlay from the host app (recording stops and saves itself). The host
app's "Recordings" screen shows the list → the steps (taps only by default) → the raw JSON
(collapsed, truncated).

Step labels prefer `contentDescription` over `text`: measured on the calculator, every button's
`text` is null and only `contentDescription` carries anything — without that field the whole
recording would be a column of blanks.

Files live in app-private internal storage, newest five kept. On a debug build:

```bash
adb exec-out run-as com.louis.overlay_demo ls app_flutter/
adb exec-out run-as com.louis.overlay_demo cat app_flutter/flow-<timestamp>.json > flow.json
```

## Solving MeowDoku

The rules: an N×N board split into N colored regions; place one cat in every row, every column
and every region, and no two cats may touch — **diagonals included** (counting only up/down/
left/right would make that rule meaningless, since one cat per row and column already guarantees
it).

The game is drawn by the Godot engine: its accessibility tree is a single empty container with no
cells in it, so the only option is to read pixels:

1. Panel → "Solve MeowDoku". The overlay first clears itself to transparent, otherwise the panel
   would sit on top of the board and end up in the capture
2. The accessibility service's `takeScreenshot` (Android 11+) returns the pixels directly: **no
   MediaProjection consent dialog, nothing in the gallery, nothing written to disk**
3. Finding the board: plot "how many colored pixels per row / per column"; the board shows up as a
   run of equally sized, equally spaced plateaus. N is measured from the screen, so 8–12 cell
   levels all work
4. Reading regions: each cell is sampled at 8 points around its rim, white (X marks, cat faces) and
   black (cat fur) samples are dropped, and the rest vote — boards played halfway with X marks
   everywhere, and the game's pattern mode, both read fine
5. Row-by-row backtracking. **A second solution means the board was misread**: when one cell lands
   in a neighbouring region, the number of colors stays the same and the earlier checks cannot
   tell; measured on the level-10 board, 42 of the 162 single-cell misreads give a wrong answer if
   only the first solution is taken, and every one of those 42 has more than one solution
6. The window shrinks to a small card placed right below the board (above it if there is no
   room), on the same side as the ball; it can be dragged, and tapping the × at its top right turns
   it back into the ball (only the ×: a tap anywhere on the card used to do it, so a tap slightly off
   "Fill" closed the card)
7. "Fill" at the top of the card: the board is captured again (you may have tapped a few cells
   after reading the answer, and it confirms this is still the same board), then every answer
   cell without a cat gets a **double tap** — in the game a single tap places an X, another tap
   removes it, and a double tap places a cat; both empty cells and cells with an X turn straight
   into a cat on a double tap. Cats already in place (yours, or one the level gives you) are
   skipped, and X marks outside the answer are left alone. While tapping, the overlay window stops
   taking touches, so a collapsed ball sitting on top of a cell does not swallow the tap; it is
   restored afterwards. A cat outside the answer stops the fill with a message instead of being
   removed for you — in practice the game turns a misplaced cat into a red X on the spot, so this
   only shows up when the reader misjudges a cell. Fill first stops a running auto tap (it does
   not resume); if another app comes to the front partway (home screen, recents, opening the host
   app), it stops before the next tap; it also stops when it cannot tell which app is in front, or
   when the system cancels a tap. The reason and how many cats were placed go into the host app's
   log and show on the panel the next time it is opened. Measured: bringing Chrome to the front
   mid-fill stopped it before the next tap, with no extra taps; a few finger taps on empty space
   did not stop it, while tapping on the board cancelled a tap and stopped it. Presumably a finger
   only cancels a tap if it lands while one is being sent (each tap takes 0.2s, with about 0.4s
   between cells), so it is not a reliable way to stop. Pressing Home, opening recents and opening
   the host app were not tested (they go through the same check as Chrome coming to the front),
   and the "cannot tell which app is in front" path was never actually hit

Verified on a real device (Android 15): a fresh 12×12 daily challenge, and level 1642 (10×10)
played down to its last cat in both normal and pattern mode — every answer matched the in-game
solution; the game's home screen correctly reports that no board was found.

Fill (2026-10-26, same device): five regular levels — 8×8 (with a cat given by the level), 9×9
and 10×10 — were all tapped through to the end, and clean boards were rated "not a single
mistake"; one of them started from a half-played board (X marks, cats, an X on an answer cell)
with the ball sitting on an answer cell. The 12×12 daily challenge was only verified up to
reading and planning: 11 cats placed with adb at the same cell centers were all recognised and
the plan came down to the last cell. Fill was not allowed to finish it, since finishing ends that
day's challenge. Re-run after adding the mid-fill guard (comparing the app in front before every
tap): one 10×10 level filled to the end; another, stopped by bringing Chrome to the front, was
solved and filled again, skipping the 4 cats already placed; and one cancelled by a finger after
placing 8 (plus 1 given by the level) had its last cell placed by a second fill.

The reader is tuned to this game's look (light background, white gaps, flat-colored cells); a
different theme or a different game is not guaranteed to work. When reading fails, the card says
why (no board, row/column count mismatch, region count mismatch, no solution, more than one
solution) instead of making up an answer.

**When testing**: reading the UI with uiautomator (mobile-mcp's element listing included) connects
a UiAutomation, and while it is connected Android **suspends every accessibility service** — the
settings screen still says "enabled", but the screenshot reports that the service is not ready.
mobile-mcp leaves `com.mobilenext.mobilecli.DeviceServer` running on the device for 30 minutes of
idle time; `adb shell kill` it and the service rebinds on its own within a second or two. Driving
the device with `adb shell input` + `adb exec-out screencap` avoids the problem altogether. To
check whether the service is bound, read Bound services in `dumpsys accessibility`: the list wraps
onto the next line, and grepping a single line misreads "bound" as "not bound".

The game's own behaviour matters too: leaving the daily challenge with the top-left back button
and coming back resets it (the timer restarts as well); it only ends once every cat is placed, and
there is one per day. A regular level keeps its progress when you leave; only "Restart" in the
top-right settings resets it. A misplaced cat costs one fish (three per level), which affects the
level's rating. The system back key does nothing on the level-complete screen; to get back home,
enter the next level and press the top-left back button there.

## Solving Find Bombs

Find Bombs (`com.zinnia.games.findbombs`, or a variant with one more segment such as its test build
`….findbombs.test`) has the same rules as MeowDoku: an N×N board split into N
regions, one bomb monster in every row, every column and every region, and no two touching, not
even diagonally. So solving and planning the Fill reuse the MeowDoku code above; only reading the
board off the screen is different (`lib/findbombs.dart`).

The panel still has a single Solve button: it first asks which app is in front, uses the reader
below for Find Bombs, and treats everything else (including "couldn't tell") as MeowDoku, as before.
The two games look like opposites — MeowDoku has a light page with white gaps between cells; Find
Bombs has a dark page — so the wrong reader would only ever say "no board"; picking by the app in
front lets the error message speak about the right game.

Find Bombs has drawn its board two ways, and both are read (told apart by whether there are black
thick lines): since 2026-12-03 every cell is a raised tile, the gaps between tiles are a dark shade of
the cell's own colour, there are **no black lines between regions**, and the board sits on a dark tray;
before that, cells were packed edge to edge with black thick lines between regions. Steps 1–5 below are
shared or describe the old board; what differs on the new one follows them.

1. **Find the board**: the largest block of pastel pixels. The grey cover before Start and the dark
   scrim of a level-complete screen or a dialog are not pastel, so those report "no board" with a
   reminder to press Start first
2. **Count the cells**: every grid line, thin or thick, crosses the whole board, so that column's
   average brightness is lower than on either side; crosses, stripes and monsters cover only a few
   cells and average out instead of making such a narrow dip. Sizes are tried from 12 down: two dips
   are picked as the first and last inner lines, and every line in between has to match. The spacing
   comes from the dips only, not from dividing the board's extent: when the striped region fills a
   whole edge row, the pastel extent comes up more than a tenth of a cell short (by the game's own
   generator, about one level in two hundred). The distance looked at on either side of a dip grows
   with the board, since thick lines are wider on dense screens. A fit is rejected if another dip at
   least half as deep as the matched ones lies off its lines: when one line can't be found, every
   second or third line still makes an evenly spaced grid, and this turns that into "couldn't count
   the cells" instead of a coarser board
3. **Split the regions**: each boundary between two cells is either a thick line (near-black, 3dp)
   or a thin one (translucent dark); cells joined by thin lines form a region. The timed-bonus region
   has yellow-and-black stripes in every cell, and the black stripes are near-black too, so a
   boundary is not judged by one point: for every position across it, the share of the boundary's
   length that is near-black is counted. The visible part of a thick line is black at every position;
   diagonal stripes are black about half the time at any fixed position. Measured: 1.00 on thick
   lines, at most 0.625 between striped cells, threshold 0.85. Where the stripes cover half of a thick
   line and the cell on the other side has a blue radar frame, only 1dp of the line shows, and that
   still has to count
4. **Cross-check**: the number of regions must equal the board size; and since every region has its
   own colour, two clearly read cells must match across a thin line and differ across a thick one —
   one missed thick line plus one extra still gives the right count, and this is what catches it.
   Finally, as with MeowDoku, more than one solution means something was misread
5. **Dug-up monsters**: the share of "solid black" in the middle of the cell (the point and one a
   short step away in each direction all near-black). The dirt mound has a dark outline too, but it
   is a thin line; a monster revealed by the X-ray Eye but not dug yet is drawn translucent, so it
   counts as not there and Fill goes on to dig it

What differs on the board drawn since 2026-12-03:

- **Counting the cells**: a horizontal grid line is more than a gap — the tile's darker bottom side
  (6% of a cell) sits right above it, and a solved region's flat tiles add a shadow below, so the dark
  band is over a tenth of a cell. The old look-around distance stayed inside that band on both sides,
  and 4×4 boards or boards entirely lying flat lost their lines; so the old distance is tried first and,
  if that fails, a second pass uses 1/40 of the board's length (still only three tenths of a cell at
  12×12). The old board is found on the first pass, as before. If both passes fail, each column (row)
  is scored by how many of its pixels are darker than both pixels that distance away, and the dips are
  found in those votes. With several rows crossed in nearly every cell, the dark rims of the crosses sit
  at the same height and the averages gain dips mid-cell; where a horizontal line runs past flat tiles
  it is fainter too, so those dips got deep enough to pass as grid lines and the cells couldn't be
  counted (the author hit this on level 154 on the Sony; crosses alone, with nothing flat, still read).
  A gap runs the whole length of a line while a cross's dark rim only covers the cross's own pixels, so
  their vote counts are far apart. If the two axes come out with different sizes, every method is run
  on both axes and the largest size found on both is taken: on the new board the horizontal lines are
  shallow with the narrow look-around and may only match every other line, halving the size (level 164,
  8×8, read as "4 rows, 8 columns" on the author's Sony)
- **Splitting the regions**: when not a single black thick line is found, colours decide. Four points
  in the lower half of each cell are sampled (12% in from the left and right at 78% height, 30% and 70%
  across at 85%): a raised tile's face shades from light to dark down to about 65% of the cell, while a
  flat tile is the plain colour 4% darker all over. Monsters, dirt and crosses are in the middle and the
  stripes run within 5% either side of a grid line, so none of the four points are covered. Colours
  are compared with the brightest channel scaled up to 255 (shade removed); raised and flat tiles of
  one colour come out identical on real screenshots, and two neighbours within 20 are the same region.
  The closest pair of the twelve colours, poison and star, differs by 41 with shade removed (sun and
  thunder, 38, in a screenshot left in Display P3). A cell with fewer than two pastel points, or two
  points each of two colours, is unreadable: it joins its neighbours only if all of them on the board
  (four; three along an edge, two in a corner) are readable and in one region; otherwise it stays
  apart, the region count comes out wrong and reading stops with an error instead of guessing
- **The timed bonus**: the stripes are a tenth of a cell wide and straddle the grid lines around the
  region (along the board's edge they are pulled inside), so the old search also caught the row of
  neighbours below the bonus region. Instead every edge around every region is looked at and counted as
  striped, clear (almost no yellow, mostly cell colour) or neither; a region counts if it has striped
  edges and no clear one. A neighbour shares some striped edges and usually has a clear one elsewhere;
  but a region enclosed by the bonus region has stripes on every edge, and an edge along the top of the
  board often fails to read clear (the light rim along a raised tile's top isn't pastel), so a region
  enclosed on three sides against the top counts too. The game only ever has one timed bonus, so when
  more than one region counts, only the one with the most striped edges is kept (the enclosing one
  never has fewer; on a tie both are kept and dug last, as before)
- **Item mode**: pixels per dp come from the width of the tray showing around the board (6dp,
  including its thin light edge; since 2026-12-31 it is 14dp on phones where the cells would reach
  into the back gesture's strips, and moved in — told apart by its share of the board's width, wide from 3% up, and the scan
  moves down by the same 14dp). The item buttons are raised now, and a lit one shades from light to
  deep yellow; its top, 255,229,102, has a blue channel of 122 in a screenshot left in Display P3, above
  the stripes' threshold — and the scan covers the top of the button. There are no cells in that band,
  so only there the blue channel may go up to 125 and the green to 240. The yellowest cell colour in sRGB,
  thunder (243,226,122), also passes that check; it is safe only because the scanned band has no cells

Fill double-taps the same way (the game takes two taps on one cell within 350ms as a dig; the ball's
two taps are about 150ms apart) and skips monsters already dug up. Two things are specific to Find
Bombs:

- **The timed-bonus monster is dug last**: digging it brings up a full-screen celebration for about
  2.8 seconds, which ignores taps for the first 600ms and closes on a tap after that. Tapping in
  order, the next cell is swallowed entirely and the one after it gets only one tap (a cross) — it
  happened on the emulator (7 of 9 dug). With the bonus last, a fresh board with its stripes still
  showing was filled in one go for three stars
- **No tapping while an item is active**: after pressing the X-ray Eye and before picking a cell, a
  tap on the board uses up the item, so Fill stops when it sees an item button lit up solid yellow
  under the board and asks you to cancel it and solve again. Only 40–100dp below the board is
  looked at: with two lines of hint text under the board the item buttons sit at 58–113dp (74–130dp
  with three lines, measured at 560dpi), while on a 16:9 screen the bottom navigation bar (which has a
  yellow "current tab" too) starts at 121dp. Pixels per dp come from the width of a thick line (always
  3dp), not from a fraction of the board's height — the board shrinks on short screens, and a fraction
  would reach into the navigation bar

Verified on 2026-11-30 on an Android 15 emulator set to the phone's 1096×2560 at 420dpi:

- Reading: 25 real screenshots covering 9×9, 10×10, 11×11 and the tutorial's 4×4; among them three
  8×8 ones at 320, 420 and 560dpi, and two at 16:9 (1080×1920, normal and with the X-ray Eye lit).
  States: fresh boards (with stripes), boards half played (crosses, faint crosses, monsters, dirt from
  a wrong dig, radar frames, the X-ray Eye), one region left, before Start, level complete, a dialog.
  Regions, monsters, the bonus region and item mode were all right; regions and answers were checked
  against the game's own generator (the tutorial board by eye)
- Other densities: 8 screenshots (7 with stripes, including the one with a radar frame next to the
  stripes) rescaled by 0.8–1.5 (about dpr 2.1–3.9), 64 cases checked cell by cell, all right.
  Rescaling adds some blur, so this is harder than a board actually drawn at that density
- Solve + Fill end to end: an 11×11 daily challenge in one go; a 10×10 continued from halfway; blocked
  while the X-ray Eye was active; a 9×9 where a cross had landed on an answer cell, dug anyway; a fresh
  10×10 with the stripes still showing, three stars; after the review fixes, one more 8×8 and a fresh
  10×10 (stripes along the top row), both filled to the end
- On the phone (Sony XQ-DQ72, Android 15, display in Display P3 by default): the first run had Fill
  cut off by the timed-bonus celebration — the screenshot came back in P3 values and the stripes'
  yellow went unrecognised (see the screenshot entry under "Locally patched third-party packages").
  With the recognition thresholds widened to accept P3 values too, Fill on a fresh board with the
  stripes still showing ran to the end without interruption, and MeowDoku still solved as before. All
  screenshots converted to P3 also read correctly (the Find Bombs repo's checker, `--p3`)

Verified for the 2026-12-03 board (same emulator, same screen settings):

- Reading: 11 new screenshots — a 9×9 before Start, fresh, after the first dig (that region lying flat),
  half played (the player's crosses, the radar's blue crosses, dirt, two monsters), with the X-ray Eye
  lit and after the bonus monster was dug; a fresh 10×10 (bonus region in the bottom-left corner); a
  fresh 11×11 daily challenge (bonus region along the right edge); the 4×4 tutorial; and 16:9 normal and
  with the X-ray Eye lit. With the 32 old-board screenshots, 43 in all, read correctly as they are,
  rescaled by 0.8–1.5 (323 cases), converted to P3, and rescaled plus P3 (46 screenshots and 350 cases
  since the three below for voting and for mismatched axes were added)
- Synthetic tests: boards drawn the new way (tray, raised and flat tiles, white and blue crosses,
  stripes on the grid lines, raised item button), 4–6 and 8–12 cells, dpr 2–4. Each of the five
  changes (the wider look-around, comparing colours with shade removed, the new bonus search when there
  is a tray, dp from the tray, the lit button's yellow) makes a test fail when taken out; so do voting,
  the rules for joining unreadable cells, treating a tie as unreadable, and not counting regions enclosed
  by the bonus region
- Voting: Find Bombs' screenshot v4_l53_crossed (level 53 with three rows crossed in nine cells each and
  the two left columns crossed, then three monsters dug, most of the bottom three rows lying flat) fails
  without voting at the original size and at ×1.1, ×1.25 and ×1.33; with it, all 44 screenshots and 332
  cases pass in all four modes. A synthetic test laid out the same way (three crossed rows, three flat
  colours) at dpr 2, 2.625 and 3.5 also fails without voting. The author's Sony screenshot has the
  ball's own error card over the bottom right (the overlay is cleared before a real capture), so it
  can't be used as a case
- Mismatched axes: on the author's Sony, level 164 (a fresh 8×8) was read as "4 rows, 8 columns", yet
  the author's system screenshot taken afterwards reads correctly — the narrow look-around finds only 4
  horizontal lines, and "4" is turned down by just one of them: it falls between the lines of a 4-cell
  grid, so it counts as an extra dip, and it is 12.1 deep while a dip has to be 12 to count. With the
  same screenshot 5% darker it drops under 12 and no longer counts, and the other three make a 4-cell
  grid; gamma 1.1 or a tenth less saturation do the same, all reading as 4 rows, 8 columns;
  the ball's own capture isn't saved, so what differed then can't be told. Find Bombs keeps the
  original and the 5% darker copy (v4_sony_l164, v4_sony_l164_dim); without this step the darker one is
  misread at 5 scales. The synthetic boards' horizontal lines are deeper than on the phone, so they
  can't reproduce it
- On the phone: on 2026-12-03 the author played a few levels on the Sony and solved them with the ball;
  most went fine (including boards after using the radar), and level 164 was misread once (above)
- Device: 2026-12-31, Solve + Fill on the Sony with Find Bombs' test build (level 16, 9×9, 14dp of
  tray): refused while the eye was on; once it was off, all 9 dug in one go without losing a heart

## Before you use it

This tool requests two high-privilege permissions (overlay window, accessibility service), can
simulate touches, capture the screen, **and record other apps' on-screen text**. Those
capabilities are official Android APIs and neutral in themselves, but **how they are used is the
user's responsibility**: on your own device and your own accounts there is no issue; using them
to interfere with someone else's system, to bypass protection measures, or in breach of a
service's terms of use is on you.

A few things are done on the privacy side: every capture path skips nodes where `isPassword()`
is true; recordings go to app-private internal storage rather than external; `allowBackup` is
off — Auto Backup's default scope **is** internal storage, so leaving it on would close the front
door and leave the back one open; event payloads travel through an in-process queue rather
than a system broadcast, so no other app can passively receive them; and the solver's screenshot
lives in memory only until the board has been read — all that is kept is the region map, its
colors, the cell positions and which cells hold a cat (Find Bombs: a dug-up bomb monster), plus
the two checks Find Bombs' Fill needs (which region carries the timed bonus, whether an item is
active), and nothing is written to disk.

The author accepts no liability for how it is used (see `LICENSE`).

## License

This project is MIT (see `LICENSE`).

The two packages under `packages/` are **modified copies** of third-party code, originally by
Iheb Briki under the MIT license; each keeps its own `LICENSE` file intact. Every change is
marked with a `LOCAL PATCH` comment in the source; the what and why are in the next section.
The fixes address genuine upstream defects or limitations upstream does not handle; there are
also a few added features (a screenshot that returns pixels, querying the window in front, drag
to X to close, the native edge snap, a "back to app" that matches the launcher), likewise listed
in the next section.

The `flutter_accessibility_service` ones have been reported upstream:

- [#46](https://github.com/X-SLAYER/flutter_accessibility_service/issues/46) — the
  `onServiceConnected` crash loop
- [#47](https://github.com/X-SLAYER/flutter_accessibility_service/issues/47) — the five capture
  defects, plus two architectural findings where no fix is proposed

The three found later in this package (the `onStartCommand` crash, processing events with nobody
listening, `dispatchGesture` ignoring its return value) have not been reported: neither issue
above had a reply as of 2026-10-22, and upstream
has not pushed since 2026-06.

None of the `flutter_overlay_window` ones were reported at first: at the time, upstream's last
release was 2025-04, a year and a half earlier. Upstream picked up again in 2026-10 (1.0.0 / 1.0.1,
with another batch merged on main since). Compared against main (`e3c3549`) on 2026-10-22: the touch
slop drag threshold, sub-pixel dragging, drag to X (a simpler version), `getScreenSize`, drags no
longer ending as taps, and snapping only after a real drag are fixed or have an equivalent upstream;
the `onStartCommand` crash, message routing, the ball ending up off-screen after rotation, no
"resumed" on reopen, and the resize height condition are all still unfixed. This repo still uses
its modified copy of 0.5.0: switching to a new release would mean redoing all of the unfixed ones
above on heavily reworked code, and upstream's drag to X would clash with the one here, so only two
fixes were ported back — `requestPermission()` never completing (upstream #187) and sub-pixel
dragging (upstream #197); see below.

- [#205](https://github.com/X-SLAYER/flutter_overlay_window/issues/205) — the `onStartCommand`
  crash (the earlier reports #177 / #181 / #186 were closed, but the code was not changed). After
  asking whether 1.0.1 had been tried, the maintainer closed it as completed on 2026-10-24, but
  main at that point (`948b6c5`) still did not check for a null intent; a comment points out the
  missing check, without asking for a reopen

## Locally patched third-party packages

Two packages are vendored with fixes (`packages/`, wired through `dependency_overrides`). Most of
the defects share a cause: **upstream assumes it is only ever registered against one engine**,
while this app has two (the host app and the overlay).

### `flutter_overlay_window` (copy of 0.5.0)

**Message routing** — `WindowSetup.messenger` is a static field, yet it is assigned in
`onAttachedToEngine`. The plugin registers against both engines and the later one (the overlay)
wins, so `OverlayService` forwarded the overlay's `shareData()` **straight back to the overlay**
and the host app never received anything. The assignment moved to `onAttachedToActivity` — only
the host engine ever gets an Activity, which is the one place the two can be told apart.

**Rotation** — the overlay window is not an Activity, so it stays where it was when the display
rotates. Measured: dragged to `y=2084` in portrait, then rotated to landscape where the viewport
is only 1033 tall — the ball ends up entirely off-screen and unreachable. Added
`onConfigurationChanged` to clamp it back. Dart's `didChangeMetrics` **is not a usable hook**:
the ball's own window is a fixed 48dp and its viewport metrics do not change on rotation, so the
callback never fires.

**Screen size after rotation** — the overlay engine lives under a Service and has no Activity,
and Flutter's embedding only pushes the display size into an engine when it can find an Activity
(confirmed by disassembling `ViewUtils.calculateMaximumDisplayMetrics` in Flutter 3.38.10), so
the overlay's `display.size` stays at the orientation the engine was created in. Measured: created
in landscape and rotated back to portrait, the "snap right once the ball's centre passes half the
width" threshold became 487dp while portrait is only 417dp wide, so dragging right always snapped
back to the left. Added `getScreenSize` (`getRealMetrics`, the same meaning as `display.size`);
the Dart side asks for it at the start of every action that needs the size. The release snap has
since moved to native code, which reads the size itself; Dart now uses it for expand/collapse.

**Restart with a null intent after the process is killed** — `onStartCommand` returned
`START_STICKY` yet read the intent unconditionally. If the process died while the overlay was up,
the system restarted the service with a null intent and it threw an NPE. A restart could not have
brought the overlay back anyway (its position and size lived in the intent that is gone), so every
return is now `START_NOT_STICKY`, plus a null check.

**Added: `openHostApp` ("back to app" now sends its intent from native code)** — the app used to
build the intent with android_intent_plus: the action was the literal string `action_main` (the
plugin passes it through instead of mapping it to `ACTION_MAIN`), and the plugin always sets the
package whenever a component is given. With the Flutter template's `taskAffinity=""`, recents only
merges two tasks whose intents are `filterEquals`, and this one never matched the launcher's.
Measured: once the host app was closed with Back (the overlay keeps the process alive and the task
stays in recents), mixing the launcher icon and "back to app" left two overlay_demo cards in
recents (using only one of them never did). It now sends what the launcher sends: `Intent.makeMainActivity(component)`
(MAIN + LAUNCHER, component only, no package) plus `NEW_TASK | RESET_TASK_IF_NEEDED`, so the
system treats both as the same task and replaces the stale card. android_intent_plus is no longer
used and has been removed.

**Dart never sees "resumed" when the overlay is reopened** — the plugin only ever sends
`appIsResumed` on show, and Flutter's `LifecycleChannel` drops a state equal to the last one, so
the overlay's Dart side only got "resumed" on the first show. `main.dart` relies on it to reset
to the ball (picker mode included) on reopen, and that reset never ran. Measured: close the overlay from the host app
while the solution card is up, reopen it, and the card is drawn squeezed into the ball's window
("OVERFLOWED"). Every show now sends inactive, then resumed. Not done as "paused" on close
instead: when the overlay is shown again right after closing, the previous onDestroy can run after
the new show (the comment on `_show` in `main.dart` records this ordering), which would leave a
visible overlay paused.

**A drag released as a tap** — the window follows the finger, so in the window's own coordinates
the pointer barely moves, and Flutter's tap slop (on Android, the platform touch slop) is only
exceeded on an event where the window happens to lag one step behind the finger. Measured with a slow drag inward from the left
edge: Flutter saw at most 13 logical px of movement, fired `onTap` on release and the panel
opened; the pre-patch build differed only in having one lagging event (26 px) in that drag — a
race, not a rule. Now, whenever the ball was dragged, Flutter gets a cancel instead of the up on
release; a plain tap is unaffected. That is also why the drag now starts at the platform touch
slop instead of upstream's 5 physical px (~2dp): otherwise a tap that wobbles more than 2dp would
count as a drag and the ball would become hard to open. Flutter takes its tap slop from the same
value, so both sides share one boundary — under it a tap for both, past it a drag for both
(measured on the Sony: a 40px wobble still opens the panel, 50px drags).

**`requestPermission()` never completes** (ported from upstream main, #187) — the plugin implements
`ActivityResultListener` but 0.5.0 never registered it, so `onActivityResult` never ran; it also
overwrote the pending result at the top of every method call, so any other call made while the
settings page was open replaced it. Measured: with the overlay permission revoked, "show" opened the
settings page; after granting and pressing Back, the overlay did not appear (`_show` was still
waiting on it) and had to be shown again. The listener is now registered on attach / reattach and
removed on detach, and only `requestPermission`'s own result is kept, cleared once answered.

**Fractions of the drag were dropped** (ported from upstream main, #197) — each event's delta was
truncated to int while `lastX` / `lastY` still advanced, so every move lost up to a pixel, and a
slow drag (under 1px per event) did not move the ball at all. Measured: once the drag had started,
moving the finger 20px in 0.5px steps moved the ball 0px. The dropped fraction is now carried to
the next event; the same moves bring the ball along the full 20px.

**Added: drag to X to close, and the release snap moved to native code** (not defects; see "Drag
to X to close"). Three implementation choices:

- The X is a separate native window, not drawn in Flutter: the plugin hosts a single Flutter
  window, so drawing it there would mean growing the ball's window to full screen mid-drag —
  exactly the ~280ms position lag, plus the coordinate origin jumping under the finger
- The X's window must be added **before** the ball's (windows of the same type stack in the order
  they are added). The first version added it when a drag started, and on video the ball was
  covered by the X for the few frames it took to slide in; now it is added as soon as the overlay
  appears and stays transparent until needed
- The snap used to move the window from Dart every 20ms through the method channel, out of step
  with the display: measured frame by frame on video, about half the frames did not move at all
  (per-frame steps 76, 0, 0, 52, 31, 0, 0, 0, 24, …). It is now a native spring driven by
  Choreographer. For the release snap Dart keeps only the toggle (`setSnapToEdge`) and "is the
  window the ball right now" (`setBallMode` — the solution card is draggable too, but neither
  snaps nor gets an X). Collapsing still places the ball at the edge from Dart, in one move rather
  than an animation

### `flutter_accessibility_service` (copy of 1.2.0)

Twelve defects. The `dispatchGesture` one was found by a review reading the code and has not been
reproduced on a device; all the others were found by measuring on a real device:

| Defect | Consequence |
|---|---|
| `nextTexts` declared and shipped, **never populated** | `nodesText` is a dead field, always empty |
| Sub-node `capturedText` put a raw CharSequence | null stringified to the literal `"null"` |
| Dart called `map['capturedText'].toString()` unconditionally | same |
| `contentDescription` never sent at all | icon-only buttons have no text, so a whole class of widgets is invisible |
| Tree depth hard-capped at 15, not settable from Dart | measured truncation; the leaves that carry the text get dropped |
| Events with a null `getSource()` dropped entirely | **clicks almost always arrive with `source=null`**, so that whole class vanished silently |
| Broadcast was a bare signal with the payload in one shared-prefs slot | back-to-back events overwrote each other |
| `performGlobalAction` checked only the settings flag and returned `true` unconditionally | a failed action looked like a successful one |
| Every event processed even with nobody listening | the system keeps an enabled service bound and the process resident; even the status-bar clock updating cost a tree walk on the main thread, a shared-prefs write and a broadcast |
| `onStartCommand` returned `START_STICKY` and read the intent unconditionally | the plugin delivers commands via `startService`, leaving the service start-requested; once the process is killed (swiped from recents, reclaimed for memory) the system restarts it with a null intent → NPE, again a few seconds later → "keeps stopping" |
| `dispatchGesture` ignored the system's return value | when the service object still exists but its connection to the system is gone, the system returns false up front and never calls back, so the Dart side's `await` never completes (when there is no service object at all, the plugin already returns false directly — see below) |
| `onServiceConnected` called `requireNonNull` on an uncached engine | guaranteed NPE when the process is started by the service → crash loop → the service never connects |

The last one was the hardest to find: the system settings screen still lists the service as
enabled, but it never actually connected, and `dispatchGesture` handles that by **silently
returning false with no log at all**. It took a log line added in the native code to see both the
`source=null` behaviour and the crash loop.

The `onStartCommand` one is the "accessibility suddenly stopped working" that actually happened:
`adb logcat -b crash` still held two NPEs a few seconds apart. To reproduce: `adb shell run-as
com.louis.overlay_demo am startservice --user 0 -n <service component>` puts the service in the
started state (without `--user 0` it is refused), then kill the process with `run-as … kill -9`.

Two features upstream does not have are also **added** (not defects). The first is
`takeScreenshot`, which returns the RGBA pixels directly. Upstream only offers `GLOBAL_ACTION_TAKE_SCREENSHOT`, which drops
a file into the gallery and shows the system screenshot UI, so the app cannot read back what it
just captured. Failures are not swallowed but mapped to `NO_ACCESS` / `TOO_FREQUENT` /
`SECURE_WINDOW` / `NOT_CONNECTED` / `UNSUPPORTED`, so the caller can say something actionable.
The service XML has to declare `canTakeScreenshot`.

Screenshot colour space (added 2026-11-30): the system hands over the screenshot in the display's
colour space. The Sony's display runs in Display P3 by default, so the values came back as P3 —
Find Bombs' main yellow 255,212,0 read as 248,214,72, its blue channel just across a recognition
threshold, so the timed-bonus stripes went unseen and Fill was cut off by the celebration; the
emulator is sRGB, so it only showed up on the phone. The plugin converts the pixels to sRGB when the
system reports another colour space (only drawing onto an sRGB bitmap really converts; a plain copy
or relabelling doesn't), **but no conversion happened on the Sony**: the values were P3, yet the
system didn't report P3. What actually fixed the phone is that the recognition thresholds accept P3
values too (the Find Bombs repo's checker converts every screenshot to P3 with `--p3`). It doesn't
convert just because the display is wide-gamut: with the phone switched to its sRGB colour mode,
that would convert wrongly. Every screenshot logs the reported colour space, and whether it was
converted, under the `SCREENSHOT` logcat tag.

The second is `getActiveWindowPackage`, which asks synchronously for the package of the window in
front (`getRootInActiveWindow`). Fill uses it before every tap to make sure the user is still in
the game; the window events on the stream arrive late, and on a device two more taps got through
after Chrome came to the front — with this method, the same test let no extra tap through.

## Known issues

**When the window changes size or position, the picture lags the parameters by ~280ms.**
Measured: the LayoutParams reported by `getOverlayPosition()` are final within 1ms, but the
window on screen takes ~283ms to catch up — the move happens at the surface/compositor layer,
out of Dart's reach.

Three mitigations are in place. **All of them mask the symptom; none fixes the cause**:

1. Draw nothing during the transition (`_BallMode.switching`)
2. `await endOfFrame` before touching the window, so what the system stretches is a blank frame
   rather than the ball
3. Reveal only after the geometry has landed (`kCollapseRevealDelay` 300ms /
   `kExpandRevealDelay` 200ms); both values were measured frame by frame

The two edges used to feel different for the same reason: expanding always anchors the window at
(0,0), so a ball on the left needs no horizontal move while one on the right travels almost a
full screen width. Item 3 evens them out.

**Window animations are still occasionally uneven at 120Hz**: sticking to the X, the edge snap and
dragging all move a small window with `updateViewLayout`, one call per frame. Per-frame steps on
video still vary (e.g. 84, 34, 52, 0) — presumably because the cross-process position update does
not always land on the same frame, though it may just be sampling aliasing in the recording;
**which of the two was not determined**. The system's bubbles are perfectly smooth because they
move views inside one large window and narrow its touchable region with a hidden API, which
ordinary apps cannot use.

**The recorder's tree dedup can skip a screen**: the fingerprint is only
`packageName + child count + first 8 text fragments`, so two visually different screens that
happen to match on those are treated as "unchanged" and the tree is skipped, leaving only the
event itself.

**Rotating while the panel is open does not re-lay it out right away**: the screen size is fetched
at the start of each action (the overlay's Dart side gets no rotation notice), so the new size
only takes effect on the next action.

**Changing the display size (resolution / density) while the app is running misplaces the card
and the collapsed ball**: the overlay engine has no Activity, so `display.devicePixelRatio` stays
at its value from when the engine was created and the computed screen size in dp is wrong.
Measured on 2026-10-26 with `wm size 720x1600` + `wm density 280`: the card went to the top of
the screen and the collapsed ball stopped mid-screen, at positions matching the old ratio. The
native side caches something similar: if the process starts under one density and the density is
changed back afterwards, the ball's window has the wrong size too (cause not investigated). Fill
taps come straight from screenshot pixels and are unaffected — that run still finished the level.
Killing and restarting the process fixes it; a different phone does not hit this, because the
engine is created on that phone (same test: after a restart the card, the ball and the taps were
all correct).

**Find Bombs: the timed-bonus monster is dug last, so with only seconds left on the countdown it may
be too late**: see "Solving Find Bombs" for why. On the emulator (debug build) Fill dug 9 cells in
about 7 seconds, while the bonus allows 30 seconds or more (longer on bigger boards), so solving right
after Start leaves plenty of time.

**Find Bombs: with about four or more lines of hint text under the board, item mode may go
unnoticed**: only 40–100dp below the board is scanned (see "Solving Find Bombs" for why), and each
extra line of hint pushes the item row down about 16dp. With two lines the reading is about 3.7 times
the threshold, with three about 2.3 times; about 35dp below the two-line position (roughly four lines)
it drops under the threshold (simulated by shifting the scan window up, not from a real four-line
screenshot). It takes a narrow screen plus an enlarged system font; if missed, Fill's first tap uses
up the item and that cell gets a cross instead — no heart is lost. The range can't go further down
without reaching the navigation bar on 16:9 screens.

**Find Bombs: a very large timed-bonus region can give "couldn't count the cells"** (the board drawn
before 2026-12-01, with stripes around every cell; since then the stripes only frame the region, and
from 12-03 they sit on its grid lines, so none run inside): the stripes run
around every cell, so a thin line inside the region with stripes on both sides loses its dip. On
synthetic boards a line still reads with 0.78 of it covered and fails at 0.89 (measured when only the
narrow pass existed; a failed count is now retried with the wide pass and voting, and these numbers
weren't re-measured); on the 4 levels in the
screenshots, assuming the riskiest region happened to be the bonus one, the worst is 0.55–0.62 (not
checked across all levels). It stops with an error rather than tapping anything; once the bonus times
out and the stripes are gone, solving works.

**With gesture navigation, a drag that starts at the screen edge can be taken by the system back
gesture**: when the ball rests on an edge and the touch lands in the outermost strip, the system
treats it as a back gesture and the overlay only receives a cancel — the ball does not move
(measured: starting 24dp from the edge works only some of the time, 42dp always works). Starting
the drag from the inner side of the ball is fine. If the system takes over mid-drag, the cancel
snaps the ball back to the edge as usual.

## Traps hit along the way (all documented in `lib/main.dart` comments)

- `showOverlay` takes width/height in px, while `resizeOverlay` and `startPosition` take dp
- `resizeOverlay` has no MATCH_PARENT sentinel for height (upstream's condition is always true),
  so it only accepts a real dp value
- Align the window with `topLeft`; centered gravity measures against the parent frame with the
  system bars removed, which differs from `display.size` by one inset
- `closeOverlay` does not rebuild the isolate (the engine is cached), so `initState` never re-runs
- `closeOverlay` also gives the overlay's Dart side **no signal at all** — it only tears down the
  native view. Timers and subscriptions there must check `isActive()` themselves, or they keep
  running after the window is gone, with the stop button no longer reachable
- Native `onStartCommand` calls `moveOverlay` once more at the end, overwriting the position set
  from the Dart side
- With `positionGravity != none`, **even a plain tap** schedules a snap-animation timer that
  fights programmatic moves over the same LayoutParams
- `dispatchGesture` coordinates are physical pixels, not dp
- A tap target underneath the ball is swallowed by our own overlay window (hence the snap toggle)
- Pick the target on `onTapUp`, not `onTapDown`: the latter swaps the widget tree while the finger
  is still down, and the following events land on the freshly built collapse gesture, closing the
  panel
- The system **hides third-party overlays on some settings screens** (anti-tapjacking) and there
  is no way around it; the accessibility service is unaffected, so recording continues meanwhile
- The overlay's `display.size` does not follow rotation (its engine has no Activity); ask the
  native side instead
- Window sizes are dp converted to whole pixels, and rounding can leave a fraction of a pixel less
  than computed: content with a hard-coded size then overflows, so let it fill the remaining
  space; a `Border` also eats into the content area and has to be counted in the size
