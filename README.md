# Pyramid Tile Counter

A small macOS app that counts the bright-pink tiles on a maze map and colors each one by how many tiles it is from the nearest light-blue tile. It needs nothing else installed.

![The app window](docs/app_window.png)

| Input map | Result |
| --- | --- |
| ![Example map](docs/example_map.png) | ![Example result](docs/example_result.png) |

Each pink tile gets a number (its distance in tiles to light blue) and a color:

| Color | Group | Distance |
| --- | --- | --- |
| Yellow | d65 | 1–4 tiles |
| Orange | d70 | 5–8 tiles |
| Blue | d75 | 9–12 tiles |
| Red | d80 | 13+ tiles |
| Gray | unreachable | no route |

Tile borders are estimated from the image, so check the numbers on the result. A player dot on the map does not block the route, but if it covers the middle of a pink tile, that one tile can be missed. A player name on the map does not open a route through a wall, but if it covers most of a pink tile, that tile can be missed.

## Install

1. Download `Pyramid-Tile-Counter.zip` from the [Releases](../../releases) page, unzip it, and move the app to Applications. Works on macOS 13 or newer, on Apple silicon and Intel Macs.
2. The app is not signed by Apple, so macOS blocks it the first time. Right-click the app, choose **Open**, then **Open** again. (On newer macOS: try to open it once, then go to System Settings → Privacy & Security and click **Open Anyway**.)

## Use

Drag a map image (PNG, JPG, WEBP, BMP or TIFF) into the window, or copy it and click **Paste Map** (⌘V). A screenshot copied to the clipboard (⌃⇧⌘4) or an image file copied in Finder both work. A full game screenshot works too: the app finds the black map panel by itself.

Click **Copy Result** (⌘C) to copy the colored, numbered map as an image, ready to paste into a chat or document. Nothing is saved to disk.

## Build from source

Needs Xcode or the Command Line Tools (`xcode-select --install`).

```bash
python3 build_app.py
```

The app is written to `build/Pyramid Tile Counter.app`. The build script uses only Python's standard library.

## Files

- `App/main.swift` – the app window (drop area, status, counts).
- `App/TileCounter.swift` – the tile counter: finds the map panel, the corridor grid and the tiles, and draws the numbered result.
- `uzone_map.py` – the original Python version of the tile counter. The app does not use it. It is kept as the reference that the Swift version is tested against, and as a command-line tool (needs numpy and Pillow: `python3 -m pip install -r requirements.txt`).
- `tools/tilecount/main.swift` – a command-line front end for `TileCounter.swift`, used by the tests.
- `build_app.py` – builds and signs (ad-hoc) the app.
- `tests/` – tests and the example map.

## Tests

Needs numpy and Pillow, and Xcode or the Command Line Tools.

```bash
python3 -m unittest discover -s tests -v
```

`tests/test_swift_port.py` builds the Swift tile counter and checks that it gives exactly the same result as `uzone_map.py` (same tiles, same depths, same pixels) on 101 maps: the example map resized, rotated, mirrored, saved as JPEG and placed inside a game screenshot, plus 40 random mazes, 10 with a large glow, 20 with a player dot and 20 with a player name.

## Python command line

```bash
python3 uzone_map.py map.png          # prints JSON: summary + result image (base64 PNG)
python3 uzone_map.py - < map.png      # read the image from standard input
```

Options: `--pink R,G,B` and `--blue R,G,B` change the tile colors; `--grid X Y --origin X Y` set the grid by hand if it is not found.

## License

[MIT](LICENSE)
