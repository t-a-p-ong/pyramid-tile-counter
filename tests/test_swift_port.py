"""Check that the Swift tile counter (used by the app) gives exactly the same result as
the Python reference (uzone_map.py) on many maps.

Run from the repo folder with: python3 -m unittest tests.test_swift_port -v
(needs Xcode or the Command Line Tools, numpy and Pillow)
"""
import json
import random
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
import uzone_map as u  # noqa: E402

SAMPLE = Path(__file__).with_name("example_map.png")


def random_maze(seed: int) -> Image.Image:
    """A maze drawn like the game map: black walls, corridors in the map colors."""
    rng = random.Random(seed)
    cols, rows = rng.randint(6, 16), rng.randint(6, 16)
    pitch = rng.randint(18, 44)
    corridor = max(6, int(pitch * rng.uniform(0.45, 0.6)))
    margin = rng.randint(10, 40)
    open_edges, seen, stack = set(), {(0, 0)}, [(0, 0)]
    while stack:
        x, y = stack[-1]
        nxt = [(x + dx, y + dy) for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))
               if 0 <= x + dx < cols and 0 <= y + dy < rows and (x + dx, y + dy) not in seen]
        if not nxt:
            stack.pop()
            continue
        n = rng.choice(nxt)
        seen.add(n)
        open_edges.add(frozenset(((x, y), n)))
        stack.append(n)
    for _ in range(rng.randint(0, cols)):  # a few loops
        x, y = rng.randrange(cols - 1), rng.randrange(rows)
        open_edges.add(frozenset(((x, y), (x + 1, y))))
    # Color regions: grow a few seeds over the maze cells.
    colors = [u.PALETTE[0]] * 3 + [u.PALETTE[1]] + list(u.PALETTE[2:])
    owner = {}
    frontier = []
    for i in range(rng.randint(3, 7)):
        cell = (rng.randrange(cols), rng.randrange(rows))
        owner[cell] = colors[i % len(colors)] if i < 2 else rng.choice(colors)
        frontier.append(cell)
    owner[frontier[0]] = u.PALETTE[1]
    while frontier:
        cell = frontier.pop(rng.randrange(len(frontier)))
        for edge in open_edges:
            if cell in edge:
                other = next(iter(edge - {cell})) if len(edge) == 2 else cell
                if other not in owner:
                    owner[other] = owner[cell]
                    frontier.append(other)
    width, height = margin * 2 + cols * pitch, margin * 2 + rows * pitch
    image = np.full((height, width, 3), (10, 10, 8), dtype=np.uint8)
    half = corridor // 2

    def center(c):
        return margin + c[0] * pitch + pitch // 2, margin + c[1] * pitch + pitch // 2

    for cell, color in owner.items():
        cx, cy = center(cell)
        image[cy - half:cy - half + corridor, cx - half:cx - half + corridor] = color
    for edge in open_edges:
        a, b = sorted(edge)
        (ax, ay), (bx, by) = center(a), center(b)
        x0, x1 = min(ax, bx) - half, max(ax, bx) - half + corridor
        y0, y1 = min(ay, by) - half, max(ay, by) - half + corridor
        image[y0:y1, x0:x1] = owner[a]
        # Color change halfway when the two cells differ.
        if owner[a] != owner[b]:
            if ax != bx:
                mid = (ax + bx) // 2
                image[y0:y1, mid:x1] = owner[b]
            else:
                mid = (ay + by) // 2
                image[mid:y1, x0:x1] = owner[b]
    # Light noise like a compressed screenshot.
    noise = np.random.default_rng(seed).integers(-3, 4, image.shape)
    return Image.fromarray(np.clip(image.astype(int) + noise, 0, 255).astype(np.uint8))


def add_glow(image: Image.Image, seed: int) -> Image.Image:
    """Large soft light circles like the game's glow: walls under them turn dark gray."""
    rng = np.random.default_rng(seed)
    pixels = np.array(image.convert("RGB")).astype(float)
    height, width = pixels.shape[:2]
    yy, xx = np.mgrid[0:height, 0:width]
    light = np.zeros((height, width))
    for _ in range(3):
        cx, cy = rng.uniform(0.25, 0.75) * width, rng.uniform(0.25, 0.75) * height
        radius = rng.uniform(0.3, 0.45) * min(width, height)
        light = np.maximum(light, np.clip(1.2 - np.hypot(xx - cx, yy - cy) / radius, 0, 1))
    pixels += light[..., None] * 20
    return Image.fromarray(np.clip(pixels, 0, 255).round().astype(np.uint8))


def add_dot(image: Image.Image, seed: int) -> Image.Image:
    """A yellow player dot with a dark outline, placed somewhere on the corridors."""
    pixels = np.array(image.convert("RGB"))
    floor = np.argwhere(pixels.max(axis=2) > 85)
    cy, cx = floor[random.Random(seed).randrange(len(floor))]
    yy, xx = np.mgrid[0:pixels.shape[0], 0:pixels.shape[1]]
    distance = np.hypot(xx - cx, yy - cy)
    pixels[distance <= 5] = (70, 62, 30)
    pixels[distance <= 3] = (222, 200, 84)
    return Image.fromarray(pixels)


def add_name(image: Image.Image, seed: int) -> Image.Image:
    """A player name with a dark outline, drawn over the corridors and walls."""
    rng = random.Random(seed)
    named = image.convert("RGB")
    x, y = rng.uniform(0.2, 0.8) * image.width, rng.uniform(0.1, 0.9) * image.height
    ImageDraw.Draw(named).text((int(x), int(y)), "PlayerName2000", anchor="mm", fill=(72, 176, 176),
                               font=ImageFont.load_default(size=22), stroke_width=1, stroke_fill=(16, 32, 32))
    return named


def variants():
    with Image.open(SAMPLE) as source:
        sample = source.convert("RGB")
    yield "example", sample
    yield "example x2 nearest", sample.resize((sample.width * 2, sample.height * 2), Image.Resampling.NEAREST)
    yield "example x1.5 bicubic", sample.resize((930, 909), Image.Resampling.BICUBIC)
    yield "example x0.8 bilinear", sample.resize((496, 485), Image.Resampling.BILINEAR)
    for angle in (90, 180, 270):
        yield f"example rotated {angle}", sample.rotate(angle, expand=True)
    yield "example mirrored", sample.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    frame = Image.new("RGB", (sample.width + 300, sample.height + 200), (28, 23, 12))
    frame.paste((20, 16, 8), (0, 0, 140, frame.height))
    frame.paste(sample, (150, 100))
    for x in range(10, frame.width - 60, 70):
        frame.paste(u.PALETTE[x // 70 % 2], (x, 20, x + 50, 70))
        frame.paste(u.PALETTE[0], (x, frame.height - 70, x + 50, frame.height - 20))
    yield "example in game screenshot", frame
    with tempfile.TemporaryDirectory() as directory:  # JPEG artifacts, decoded once by Pillow
        path = Path(directory) / "map.jpg"
        sample.save(path, quality=85)
        with Image.open(path) as jpeg:
            yield "example jpeg q85", jpeg.convert("RGB")
    yield "black image", Image.new("RGB", (120, 90), "black")
    for seed in range(40):
        yield f"random maze {seed}", random_maze(seed)
    for seed in range(10):
        yield f"random maze {seed} with glow", add_glow(random_maze(seed), seed)
    for seed in range(20):
        yield f"random maze {seed} with player dot", add_dot(random_maze(seed), seed)
    for seed in range(20):
        yield f"random maze {seed} with player name", add_name(random_maze(seed), seed)


class SwiftMatchesPython(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        cls.tool = Path(cls.work.name) / "tilecount"
        subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "5",
                        "-module-cache-path", str(Path(cls.work.name) / "cache"),
                        str(ROOT / "App" / "TileCounter.swift"), str(ROOT / "tools" / "tilecount" / "main.swift"),
                        "-o", str(cls.tool)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def compare(self, name, image):
        work = Path(self.work.name)
        source, colored, labels = work / "in.png", work / "colored.png", work / "labels.bin"
        for path in (colored, labels):
            path.unlink(missing_ok=True)
        image.save(source)
        done = subprocess.run([str(self.tool), str(source), str(colored), str(labels)], capture_output=True)
        try:
            expected = u.analyze(image)
        except ValueError:
            self.assertEqual(done.returncode, 1, f"{name}: Python failed but Swift did not")
            return "error in both"
        self.assertEqual(done.returncode, 0, f"{name}: {done.stderr.decode()}")
        actual = json.loads(done.stdout)
        want = expected["summary"]
        got = actual["summary"]
        for key in ("counts", "total_pink_tiles", "first_junction_center", "ignored_pink_speck_pixels"):
            self.assertEqual(got[key], want[key], f"{name}: {key}")
        for key in ("grid_pitch_pixels", "corridor_width_pixels"):
            self.assertTrue(np.allclose(got[key], want[key], atol=0.0011), f"{name}: {key}")
        self.assertEqual([(r["x"], r["y"], r["depth"], r["category"]) for r in actual["rows"]],
                         [(r["x"], r["y"], r["depth"], r["category"]) for r in expected["rows"]], f"{name}: rows")
        swift_labels = np.fromfile(labels, dtype=np.int32).reshape(expected["labels"].shape)
        self.assertTrue(np.array_equal(swift_labels, expected["labels"]), f"{name}: tile pixels differ")
        with Image.open(colored) as result:
            self.assertTrue(np.array_equal(np.array(result.convert("RGB")), np.array(expected["colored"])),
                            f"{name}: colored map differs")
        return f"{want['total_pink_tiles']} tiles"

    def test_all_maps(self):
        report = []
        for name, image in variants():
            with self.subTest(name):
                report.append(f"{name}: {self.compare(name, image)}")
        print("\n" + "\n".join(report))


if __name__ == "__main__":
    unittest.main()
