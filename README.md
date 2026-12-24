# EdgeWheel

A macOS menu bar app that converts files with a wheel. In Finder, hold Shift and
press a file until the wheel opens, then drag it to a format and let go. Or start
dragging first and then tap Shift. Everything happens on your Mac; there is no network code.

## What it does

- **Wheel:** four rings, Convert, Tools, Actions and Favorites. Tap a ring key or scroll to switch.
  The result is saved next to the original, which is never changed or overwritten.
- **Favorites:** up to eight conversions and actions you choose in Settings, after a slice that
  repeats what you did last. Only what works for the files at hand is shown.
- **Convert:** images (WebP and AVIF too), video, sound (MP3 too), documents, PDFs, spreadsheets and archives.
  - **Markdown** to Word, HTML, RTF and PDF with its headings, lists, tables and links, and back from
    Word and HTML. Pictures in a Word file are left out of the Markdown; ones on the web are never downloaded.
  - **CSV and Excel** both ways, and to PDF. Phone numbers, postcodes and long numbers stay as typed.
    From Excel you get the values, not formulas, colours or charts, and no hidden sheets; a workbook
    with several sheets becomes a folder of CSV files.
  - **RAR** archives open or become a ZIP. Ones with a password or split into parts are refused.
  - WebP holds the first frame of an animation, and no photo details such as date or place.
- **Undo:** the menu can put the last results in the Trash, or take back a move or rename. Results
  you changed since are left alone. The list is kept until the app quits.
- **Rename…:** number files, add their date, or find and replace, with a preview. Extensions stay,
  and nothing is overwritten.
- **Trim…:** keep part of a video or sound file. Video is copied without quality loss, so the new
  file can still contain a moment from before the start, hidden during playback. Don't rely on it to
  remove something private.
- **Corner Wheel** (optional): select files in Finder and rest one finger in the trackpad's
  top left corner for a moment. Click a slice, or use the arrow keys and Return. Escape,
  the middle or a click elsewhere cancels.
- **Edges** (optional): slide one finger along the trackpad's right edge for volume and its
  left edge for brightness. Tapping and swiping can mute and control media.
- **PDF to Word:** keeps the text with its fonts, sizes and colors, and brings pictures, logos and
  drawings along. Ordinary pages become running text. Slides, forms and pages with columns or
  tables keep everything at its place: the text in text boxes, the drawings as a picture below
  it. Tables look the same but aren't Word tables, and links aren't clickable. A font this Mac
  doesn't have is replaced by a similar one. Scanned pages are read with text recognition, which
  gives plain text and can misread a word. Password-protected and copy-protected PDFs are refused
  with an explanation.

## Install

You need a Mac with Apple silicon (M1 or later) and macOS 13 or later.

1. Download `EdgeWheel-1.0.0.dmg` from the
   [latest release](https://github.com/murtazaaydogdu95-sys/edgewheel/releases/latest).
2. Open it and drag EdgeWheel to Applications.
3. Open EdgeWheel. It lives in the menu bar and has no Dock icon.

## Permissions

EdgeWheel asks for nothing at launch. Each part can be turned on or off by itself in Settings.

| Part | Permission | Why |
|---|---|---|
| Wheel while dragging | none | |
| Corner Wheel | Automation → Finder | To read which files are selected |
| Edges | Accessibility | To change volume and brightness and hold the pointer still |

Edges and Corner Wheel read touches through MultitouchSupport, a private part of macOS. If
an update changes it, those two stop working and the rest carries on.

## Status

An early version, tested on macOS 26 only; it is built to run on macOS 13 and later. See the
[plan](docs/dev/edgewheel-plan.md) and the [acceptance list](docs/dev/acceptance.md).

## Building

You need an Apple silicon Mac, Xcode 26 or later and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

| Command | What it does |
|---|---|
| `make run` | Builds and opens the app |
| `make test` | Runs all tests |
| `make cli` | Builds the `edgewheel` command and prints its path |
| `make release` | Builds, signs, notarizes and packs the download; needs a Developer ID |
| `make clean` | Removes the build output |

Builds are signed ad hoc. To use your own certificate, see
[`Converter/Signing.xcconfig`](Converter/Signing.xcconfig). The app's name and
bundle ID are set at the top of [`Converter/project.yml`](Converter/project.yml).

## Credits

EdgeWheel is built on [Swivel](https://github.com/jonathanlotan/Swivel) by
Jonathan Lotan, and uses trackpad code from
[TrackEdge](https://github.com/apurv-1/trackedge) by Apurv Gupta, both MIT
licensed. It writes WebP with [libwebp](https://chromium.googlesource.com/webm/libwebp) (BSD) and
MP3 with [LAME](https://lame.sourceforge.io) (LGPL); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
