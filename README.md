# EdgeWheel

A macOS menu bar app that converts files with a wheel. In Finder, hold Shift and
press a file until the wheel opens, then drag it to a format and let go. Or start
dragging first and then tap Shift. Everything happens on your Mac; there is no network code.

Optionally, slide one finger along the trackpad's right edge for volume and its left
edge for brightness (Settings › Edges). This needs Accessibility permission; the
wheel doesn't.

To use the wheel without dragging, select files in Finder and rest one finger in the
trackpad's top left corner for a moment (Settings › Corner Wheel). This needs
permission to ask Finder what is selected.

PDF to Word keeps the text, with bold, italic, sizes, paragraphs and page breaks. It is
not a copy of the layout: tables, columns, images and forms may be lost. Scanned,
password-protected and copy-protected PDFs are refused with an explanation.

**Early development.** See the
[plan](docs/dev/edgewheel-plan.md).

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
