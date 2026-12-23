# EdgeWheel plan (phase 0)

Status: phases 1 to 4 are built. Phases 1 and 2 passed their hands-on tests; phases 3 and 4 wait for one. The corner trigger is still open, pending one trackpad measurement.

## Baseline

| Item | Result |
|---|---|
| Mac | macOS 26.5 (25F71), Apple M4 Pro, arm64 |
| Xcode / Swift | 26.5 (17F42) / 6.3.2 |
| XcodeGen | Missing at first; 2.49.1 installed for phase 1 |
| Signing | One Apple Development and one Developer ID Application identity in the keychain |
| Input devices | Built-in trackpad (family 111) and a Magic Mouse (family 112) |
| Tap to click | Off for the built-in trackpad and for Bluetooth trackpads |

Sources, at the exact commits in the brief, both MIT:

- Swivel `acc93dd00932725c6f52e2af487a76c6db74e661`
- TrackEdge `2a3c10479bd597922fa94f6cb5e2271819a85eec`

| Suite | Executed | Failed | Skipped |
|---|---|---|---|
| TrackEdge | 20 | 0 | 0 |
| ConverterCore | 93 | 0 | 0 |
| Swivel app | 121 | 0 | 3 (README image rendering, opt-in by environment variable) |

The app suite ran from the checked-in Xcode project, because XcodeGen is missing.

## Code compared with the brief

The brief's description matched the code that was read. Additions that affect the work:

- The engine already requires both taps of a double tap to be in the same zone. The new corner needs a test, not a new rule.
- `EdgeGestureEngine.reset()` clears `waitingForAllUp`, so a finger still resting could start a new gesture. Interruption needs its own method that keeps waiting until all fingers lift.
- `AppModel.init` asks for Accessibility at launch. That must not be carried over.
- `CursorFreeze` keeps an active event tap on the main run loop that receives every mouse move and scroll. Enable it only during a slide, so it costs nothing at rest and a busy main thread cannot delay the pointer.
- Touch frames reach the main actor asynchronously. A mouse-button check must therefore happen when a frame is handled, not only on mouse events.
- A drag can start while the click wheel is open, and there is one panel. The drag wins: the click session closes first.
- PDFs opened with only an owner password are not locked, but report `allowsCopying == false`. The existing PDF to text converter ignores that flag.

## Probes

Throwaway code, outside the repository.

### Reading the Finder selection: works

A raw Apple event asks for the selection as aliases, from a background thread, with a 2 second timeout. No AppleScript text is built, so quoting cannot go wrong.

- 10 of 10 files correct: spaces, single and double quotes, backslash, colon, emoji and accents.
- First call 41-87 ms, median after that 8-13 ms.
- One file: correct in 8 of 8 controlled runs. Desktop: one item returned.
- In the first session, the one-file and desktop reads returned 0 items. This did not recur. Someone was using the Mac at the time, so a changed selection is likely but not proven. Retest in phase 3.
- Not tested: denied permission and the timeout itself. The host process already had Automation access.

### Opening the wheel without disturbing Finder: works

A stand-in panel (`.nonactivatingPanel`), not the real wheel:

- With `canBecomeKey` true it became key in 13.9 ms. Finder stayed frontmost and the 10-file selection was unchanged after closing.
- It received synthetic arrow keys, Escape and a click.
- With `canBecomeKey` false it showed without taking the keyboard, as the drag wheel does now.
- While the panel is key it takes **all** typing. It also received one key press the probe had not sent. Keep the session short, and close on unknown keys or loss of key status.

### PDF to .docx: works, with one gap

- PDFKit and AppKit ran off the main thread. Bold, italic, font size and accents survived writing and reopening.
- A form feed between pages becomes a real Word page break (`<w:br w:type="page"/>`).
- **Gap:** every visual PDF line becomes its own Word paragraph. The converter must join lines using line geometry, conservatively.
- An image-only PDF gives no text, so it can be refused. A password-protected PDF reports `isLocked`.
- Reopening adds one trailing newline; tests must allow for that.
- Checked by reopening with AppKit and inspecting the XML. Not opened in Microsoft Word.

### Suppressing clicks from a corner tap: possible, but in conflict with the requirements

Measured with synthetic clicks on a test window: an event tap dropped exactly the 20 marked clicks (40 events) and passed all 20 others. Callback time was 0.2 microseconds median, 24 microseconds maximum.

Dropping is not the problem; knowing which click to drop is. With tap to click on, the click of tap 1 is expected before tap 2 exists. At that moment there are three choices:

1. Pass it: Finder may change the selection.
2. Drop it: an ordinary single tap in the corner is lost.
3. Hold it until the double-tap window closes: an ordinary corner tap is delayed by up to about 0.4 s.

Each breaks a requirement: selection unchanged, no lost clicks, no noticeable delay. With tap to click off there is no conflict.

**Recommendation:** hold one finger still in the corner for 0.4 s. It needs no click suppression and behaves the same with either setting. To be confirmed on a real trackpad: that a hold produces no click with tap to click on, and how often a resting finger triggers it by accident.

`cornerprobe` measures this. It only listens, and reports tap durations, the time from lift to click, holds, and clicks near a corner touch. First real finger data, with tap to click presumably still off (from a screenshot, so without click counts):

- 12 taps recognised in the corner, 74-148 ms, well below the 400 ms hold.
- One hold of 461 ms recognised. One touch of 1.8 s ended up moving more than allowed.

**Still to be measured by the user:** the same with tap to click on, and accidental holds in normal use.

## Decisions made

- Import Swivel as one unmodified snapshot commit that names its source hash, then change it in small commits on a branch.
- Name and bundle ID live in one place in `project.yml`. Swift code reads them from the bundle; tests, Makefile and extension derive them.
- `BUILD_ROOT` becomes `~/Library/Caches/EdgeWheel`.
- Signing identity comes from an untracked local config file, with ad hoc signing as the fallback.
- `PDFToWordConverter` lives in the app, next to `RichTextPDFConverter`.
- One `RadialPanel` with an input mode, `.drag` or `.click`. Only `.click` may become key.

## Phases

1. **Base:** snapshot, rename, remove Swivel publishing material, own icon, notices. All 234 baseline tests accounted for.
2. **Edges:** `EdgeInput` package, Swift 6 concurrency, interruption by mouse button or open wheel, cursor always restored. Stop for hands-on test.
3. **Corner wheel:** corner trigger as chosen, Finder selection, click and keyboard control. Stop for hands-on test.
4. **PDF to Word:** converter, line joining, error cases, cancelling.
5. **Settings and finish:** two tabs, permission status, first launch, README, changelog, CI, acceptance list.

## Phase 2 notes

- `EdgeInputCore` has `EdgeTouch`, `EdgeControl` and `EdgeSurface`, renamed from TrackEdge's more general names.
- The cursor's event tap is switched on only during a slide. A drag event passes through and ends the freeze. If touch frames stop for 0.5 s during a slide, the cursor is released.
- With the edges off or not allowed, no touch device is opened.
- Not carried over: TrackEdge's volume and brightness readouts in the menu, and its light/dark setting. The app follows the system.

## Phase 3 notes

- The hold fires while the finger still rests, once per touch, and works without Accessibility.
- The wheel shows at once; the selection is loaded when Finder answers, and ignored if the wheel was closed meanwhile.
- Besides left, right, Return and Escape, up and down switch rings, because the keyboard has no scroll. Any other key closes the wheel, so typing never disappears into it for long.
- Still to be measured by hand: that a hold gives no click with tap to click on.

## Phase 4 notes

- Lines are joined only when the next word would not have fitted on the line, the spacing is normal and the line is long enough. When in doubt a line stays its own paragraph.
- A visible hyphen at a line end stays ("treat-ment"), because it may belong to the word. Only soft hyphens are removed.
- Text colours are dropped: white text on a dark PDF background would be invisible in Word.
- Tried on six PDFs from other producers that ship with macOS, Xcode and Homebrew (411 pages): no characters lost compared with what PDFKit reads, under a second each.
- Not opened in Microsoft Word itself.

## Risks

| Risk | Handling |
|---|---|
| Accidental hold in the corner | Measure first; require little movement and one finger |
| Private MultitouchSupport changes in a macOS update | Loaded with `dlopen`; the rest of the app keeps working |
| Cursor stays hidden | One owner for freeze state; release on every exit path; tests |
| Accessibility asked again after each build | Sign with the Apple Development identity |
| Line joining merges lists or tables wrongly | Conservative rules; documented as text-faithful only |
| Only macOS 26.5 is available here | macOS 13 support is compiled for, not run |

## Open decisions

None.

Settled: PDFs that open without a password but forbid copying are refused. the corner wheel opens by holding a finger still for 0.4 s, chosen by the user; no clicks are suppressed. XcodeGen is installed, and local builds use the Apple Development identity through the untracked `Converter/Signing.local.xcconfig`.
