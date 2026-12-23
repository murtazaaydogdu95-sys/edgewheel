# EdgeWheel

A macOS menu bar app that converts files with a wheel. In Finder, hold Shift and
press a file until the wheel opens, then drag it to a format and let go. Or start
dragging first and then tap Shift. Everything happens on your Mac; there is no network code.

## What it does

- **Wheel:** three rings, Convert, Tools and Actions. Tap a ring key or scroll to switch.
  The result is saved next to the original, which is never changed or overwritten.
- **Corner Wheel** (optional): select files in Finder and rest one finger in the trackpad's
  top left corner for a moment. Click a slice, or use the arrow keys and Return. Escape,
  the middle or a click elsewhere cancels.
- **Edges** (optional): slide one finger along the trackpad's right edge for volume and its
  left edge for brightness. Tapping and swiping can mute and control media.
- **PDF to Word:** keeps the text, with bold, italic, sizes, paragraphs and page breaks. It is
  not a copy of the layout: tables, columns, images and forms may be lost. Scanned,
  password-protected and copy-protected PDFs are refused with an explanation.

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
| `make clean` | Removes the build output |

Builds are signed ad hoc. To use your own certificate, see
[`Converter/Signing.xcconfig`](Converter/Signing.xcconfig). The app's name and
bundle ID are set at the top of [`Converter/project.yml`](Converter/project.yml).

## Credits

EdgeWheel is built on [Swivel](https://github.com/jonathanlotan/Swivel) by
Jonathan Lotan, and uses trackpad code from
[TrackEdge](https://github.com/apurv-1/trackedge) by Apurv Gupta. Both are MIT
licensed; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
