# Pyramid Tile Counter

A small macOS app that counts the bright-pink tiles on a maze map and colors each one by how many tiles it is from the nearest light-blue tile.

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

Tile borders are estimated from the image, so check the numbers on the result.

## Install

1. You need macOS 13 or newer and Python 3 with numpy and Pillow:
   ```bash
   python3 -m pip install numpy Pillow
   ```
2. Download `Pyramid-Tile-Counter.zip` from the [Releases](../../releases) page, unzip it, and move the app to Applications.
3. The app is not signed by Apple, so macOS blocks it the first time. Right-click the app, choose **Open**, then **Open** again. (On newer macOS: try to open it once, then go to System Settings → Privacy & Security and click **Open Anyway**.)

The app looks for Python in this order: the Python that built it, `/opt/homebrew/bin/python3`, `/usr/local/bin/python3`, the python.org install, `/usr/bin/python3`. It uses the first one that has numpy and Pillow.

## Use

Drag a map image (PNG, JPG, WEBP, BMP or TIFF) into the window. A full game screenshot works too: the app finds the black map panel by itself. Nothing is saved to disk.

## Command line

```bash
python3 uzone_map.py map.png          # prints JSON: summary + result image (base64 PNG)
python3 uzone_map.py - < map.png      # read the image from standard input
```

Options: `--pink R,G,B` and `--blue R,G,B` change the tile colors; `--grid X Y --origin X Y` set the grid by hand if it is not found.

## Build from source

Needs Xcode or the Command Line Tools (`xcode-select --install`).

```bash
python3 build_app.py
```

The app is written to `build/Pyramid Tile Counter.app` (works on Apple silicon and Intel Macs).

## Files

- `UzoneMap.swift` – the app window (drop area, status, counts). It sends the image to the Python script and shows the result.
- `uzone_map.py` – the tile counter.
- `build_app.py` – builds and signs (ad-hoc) the app.
- `tests/` – tests and the example map.

## Tests

```bash
python3 -m unittest discover -s tests -v
```

## License

[MIT](LICENSE)
