"""Run from the repo folder with: python3 -m unittest discover -s tests -v"""
import base64
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import uzone_map as u  # noqa: E402


def row_cells(blue_at, count, step=10):
    """A straight corridor of `count` maze cells; returns partition_tiles inputs."""
    xs, ys = [5 + step * i for i in range(count)], [5, 15]
    graph = {}
    for x in range(xs[0], xs[-1] + 1):
        graph[x, 5] = {(x + dx, 5) for dx in (-1, 1) if xs[0] <= x + dx <= xs[-1]}
    for y in ys:
        graph.setdefault((xs[0], y), set())
    graph[xs[0], 15] = set()
    pink = np.zeros((20, xs[-1] + 6), dtype=bool)
    blue = np.zeros_like(pink)
    pink[0:10, :] = True
    for i in blue_at:
        pink[0:10, xs[i] - 5:xs[i] + 5] = False
        blue[0:10, xs[i] - 5:xs[i] + 5] = True
    return graph, pink, blue, xs, ys


class RouteTests(unittest.TestCase):
    def test_thresholds_with_known_tile_chain(self):
        graph, pink, blue, xs, ys = row_cells([0], 17)
        tile_map, tiles = u.partition_tiles(graph, pink, blue, xs, ys)
        for i in range(1, 17):
            self.assertEqual(tiles[tile_map[5, xs[i]]]["depth"], i)
        counts = {key: sum(t["kind"] == 1 and t["band"] == key for t in tiles)
                  for key in ("d65", "d70", "d75", "d80")}
        self.assertEqual(counts, {"d65": 4, "d70": 4, "d75": 4, "d80": 4})

    def test_nearest_of_multiple_blue_sources(self):
        graph, pink, blue, xs, ys = row_cells([0, 10], 11)
        tile_map, tiles = u.partition_tiles(graph, pink, blue, xs, ys)
        self.assertEqual([tiles[tile_map[5, x]]["depth"] for x in xs],
                         [0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 0])

    def test_disconnected_tile_is_unreachable(self):
        # A wall between cells 2 and 3 cuts the route, so tiles 3+ never reach blue.
        graph, pink, blue, xs, ys = row_cells([0], 6)
        for p in [(x, 5) for x in (xs[2] + 4, xs[2] + 5)]:
            for q in list(graph[p]):
                if q[0] > p[0]:
                    graph[p].discard(q)
                    graph[q].discard(p)
        tile_map, tiles = u.partition_tiles(graph, pink, blue, xs, ys)
        self.assertEqual(tiles[tile_map[5, xs[2]]]["depth"], 2)
        self.assertIsNone(tiles[tile_map[5, xs[3]]]["depth"])
        self.assertEqual(tiles[tile_map[5, xs[3]]]["band"], "unreachable")

    def test_few_pink_pixels_in_red_cell_are_not_a_pink_tile(self):
        graph, pink, blue, xs, ys = row_cells([0], 4)
        floor = pink | blue
        red = slice(xs[3] - 5, xs[3] + 5)
        pink[0:10, red] = False
        pink[4:7, xs[3]:xs[3] + 3] = True  # a small pink-looking speck in red floor
        tile_map, tiles = u.partition_tiles(graph, pink, blue, xs, ys, floor)
        self.assertEqual(tiles[tile_map[5, xs[3]]]["kind"], 0)
        self.assertEqual(sum(t["kind"] == 1 for t in tiles), 2)

    def test_graph_bridges_a_name_label_but_not_a_wall(self):
        # A 2-pixel gap (player name drawn over the floor) is still connected.
        walk = np.ones((25, 45), dtype=bool)
        walk[:, 21:23] = False
        graph = u.corridor_graph(walk, [10, 34], [12], width=8)
        seen, todo = {(10, 12)}, [(10, 12)]
        while todo:
            for q in graph[todo.pop()] - seen:
                seen.add(q)
                todo.append(q)
        self.assertIn((34, 12), seen)

    def test_graph_does_not_cross_a_wall(self):
        # Real walls are about one corridor width thick; half of that still blocks.
        walk = np.ones((25, 45), dtype=bool)
        walk[:, 20:24] = False
        graph = u.corridor_graph(walk, [10, 34], [12], width=8)
        self.assertNotIn((22, 12), graph)
        self.assertEqual(len(graph[10, 12]), 0)
        self.assertEqual(len(graph[34, 12]), 0)

    def test_graph_passes_a_player_dot_but_not_a_wall(self):
        # The dot's dark outline covers the middle of the floor; the lower part stays open.
        def linked(walk):
            graph = u.corridor_graph(walk, [10, 28], [12], width=9)
            seen, todo = {(10, 12)}, [(10, 12)]
            while todo:
                for q in graph.get(todo.pop(), set()) - seen:
                    seen.add(q)
                    todo.append(q)
            return (28, 12) in seen
        walk = np.zeros((25, 40), dtype=bool)
        walk[8:17, 6:33] = True
        for left in (17, 26):  # between two tiles, and on a tile center
            dotted = walk.copy()
            dotted[8:13, left:left + 4] = False
            self.assertTrue(linked(dotted), f"dot at {left}")
        walk[8:17, 15:24] = False
        self.assertFalse(linked(walk))

    def test_graph_does_not_cross_a_wall_under_a_name(self):
        # Letters over the wall look like floor, but they are not a corridor color.
        walk = np.ones((25, 45), dtype=bool)
        colored = walk.copy()
        colored[:, 17:28] = False
        graph = u.corridor_graph(walk, [10, 34], [12], width=12, colored=colored)
        self.assertEqual((len(graph[10, 12]), len(graph[34, 12])), (0, 0))
        # The same letters over a passage leave some of its floor visible.
        colored[6:8, :] = True
        graph = u.corridor_graph(walk, [10, 34], [12], width=12, colored=colored)
        self.assertIn((22, 12), graph)

    def test_default_palette_excludes_salmon_shading(self):
        rgb = np.array([[u.PALETTE[0], u.PALETTE[2], (207, 151, 146), u.PALETTE[3]]], dtype=np.uint8)
        _, pink, _, _ = u.masks(rgb, u.PALETTE[0], u.PALETTE[1])
        self.assertEqual(pink.tolist(), [[True, False, False, False]])


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sample = Path(__file__).with_name("example_map.png")
        if not cls.sample.exists():
            cls.sample = Path(__file__).resolve().parent.parent / "example_map.png"

    def test_sample_map_and_nonpink_preservation(self):
        if not self.sample.exists():
            self.skipTest("Example image not present")
        with Image.open(self.sample) as image:
            result = u.analyze(image)
            original = np.array(image.convert("RGB"))
        self.assertEqual(result["summary"]["counts"]["unreachable"], 0)
        self.assertGreater(result["summary"]["total_pink_tiles"], 0)
        changed = np.any(np.array(result["colored"]) != original, axis=2)
        self.assertTrue(np.array_equal(changed, result["labels"] >= 0))
        self.assertFalse(changed[:, :440].any(), "Salmon and purple must remain unchanged")
        self.assertEqual(sum(result["summary"]["counts"].values()), len(result["rows"]))

    def test_missing_pink_fails_clearly(self):
        with self.assertRaisesRegex(ValueError, "No bright-pink"):
            u.analyze(Image.new("RGB", (100, 100), "black"))

    def test_reference_rectangle_counts_as_one_tile(self):
        if not self.sample.exists():
            self.skipTest("Example image not present")
        with Image.open(self.sample) as image:
            result = u.analyze(image)
        rectangle = result["labels"][168:197, 565:582]
        tile_ids = set(int(v) for v in rectangle.flat if v >= 0)
        self.assertEqual(len(tile_ids), 1)
        matching_rows = [r for r in result["rows"] if 565 <= r["x"] <= 582 and 168 <= r["y"] <= 197]
        self.assertEqual(len(matching_rows), 1)
        self.assertEqual(matching_rows[0]["depth"], 1)

    def test_resizing_sample_keeps_counts(self):
        if not self.sample.exists():
            self.skipTest("Example image not present")
        with Image.open(self.sample) as image:
            small = u.analyze(image)
            large = u.analyze(image.resize((image.width * 2, image.height * 2), Image.Resampling.NEAREST))
        self.assertEqual(small["summary"]["counts"], large["summary"]["counts"])

    def test_full_screenshot_is_cropped_to_map_panel(self):
        if not self.sample.exists():
            self.skipTest("Example image not present")
        with Image.open(self.sample) as image:
            plain = u.analyze(image)
            # Game-like frame: brown background with colored UI buttons around the map.
            frame = Image.new("RGB", (image.width + 300, image.height + 200), (28, 23, 12))
            frame.paste((20, 16, 8), (0, 0, 140, frame.height))  # darker shadow area
            frame.paste(image.convert("RGB"), (150, 100))
            for x in range(10, frame.width - 60, 70):
                frame.paste(u.PALETTE[x // 70 % 2], (x, 20, x + 50, 70))
                frame.paste(u.PALETTE[0], (x, frame.height - 70, x + 50, frame.height - 20))
            framed = u.analyze(frame)
        self.assertEqual(plain["summary"]["counts"], framed["summary"]["counts"])

    def test_glow_over_the_map_does_not_crop_it(self):
        # A large glow makes the walls under it dark gray instead of black.
        from test_swift_port import add_glow, random_maze
        for seed in range(10):
            plain = random_maze(seed)
            glowing = add_glow(plain, seed)
            with self.subTest(seed=seed):
                self.assertEqual(u.map_region(np.array(glowing)), (0, 0, plain.width, plain.height))
                self.assertEqual(u.analyze(glowing)["summary"]["counts"], u.analyze(plain)["summary"]["counts"])

    def test_cli_reads_stdin_and_writes_nothing(self):
        if not self.sample.exists():
            self.skipTest("Example image not present")
        script = Path(u.__file__).resolve()
        with tempfile.TemporaryDirectory() as directory:
            done = subprocess.run([sys.executable, str(script), "-"], cwd=directory,
                                  input=self.sample.read_bytes(), capture_output=True, check=True)
            self.assertEqual(list(Path(directory).iterdir()), [])
        result = json.loads(done.stdout)
        self.assertGreater(result["summary"]["total_pink_tiles"], 0)
        self.assertTrue(base64.b64decode(result["image"]).startswith(b"\x89PNG"))

    def test_cli_bad_image_gives_short_error(self):
        script = Path(u.__file__).resolve()
        done = subprocess.run([sys.executable, str(script), "-"], input=b"not an image",
                              capture_output=True)
        self.assertEqual(done.returncode, 1)
        self.assertTrue(done.stderr.startswith(b"Error:"))


if __name__ == "__main__":
    unittest.main()
