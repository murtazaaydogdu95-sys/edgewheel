# Acceptance list

"Tests" means automated tests cover it. "User" means a person confirmed it on a real Mac.
"Open" still needs a person; a build or test can't prove it.

| Check | State |
|---|---|
| Right edge changes volume, left edge brightness | Tests, user |
| Two-finger scrolling never triggers an edge | Tests, user |
| Dragging a file along the edges changes nothing | Tests, user |
| The drag wheel opens without Accessibility | Open: only tried with it granted |
| Corner opens the wheel for 1 and 10 files | Tests; open on a real trackpad |
| 20 corner holds open no file and keep the selection, tap to click on and off | Open |
| Escape, middle and outside click cancel without a new file | Tests; outside click open |
| Word to PDF and PDF to Word save beside the original | Tests; open in Word or Pages |
| PDF to Word keeps pictures and the layout of slides, and loses no letters | Tests; compared in Quick Look with a 37-page presentation and 42 languages of a license; open in Word and Pages |
| Converting twice overwrites nothing | Tests |
| Denied permission explains itself, with no repeated prompts | Tests; open with macOS's own prompt |
| Pointer is normal after sleep, switching off and quitting mid-slide | Tests for ending a slide; open for real sleep and quit |
| Favorites and Repeat show only what fits the files | Tests; open with a real drag |
| Undo leaves originals and changed results alone | Tests with a stand-in Trash; open with the real one |
| Renaming never overwrites, and a failure restores every name | Tests |
| Trim cuts at the chosen moment | Tests; dragging the handles is open |
| A scanned PDF gives readable Word text | Tests with a made-up scan; open with a real scan |
| WebP and MP3 open elsewhere and match the original | Tests; ffmpeg reads both |
| RAR 4 and 5 archives extract; a password or a split archive is refused | Tests with small real archives; open with a large one |
| Markdown to Word and back keeps headings, lists, tables and links | Tests, real sample files; open in Word |
| CSV and Excel keep every value | Tests, real Excel files; open in Excel |
| Works with the network off | Test finds no network code; open in use |

Measured on macOS 26.5, M4 Pro: about 0.1 s of processor time in 30 s with the app running.
Not run: macOS 13 to 15, more than one screen, VoiceOver by ear, the CI workflow (nothing is pushed).
