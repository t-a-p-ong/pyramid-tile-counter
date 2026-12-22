#!/usr/bin/env python3
"""Count and recolor bright-pink maze tiles by their shortest route to cyan."""
from __future__ import annotations

import argparse
import base64
import io
import json
import math
import sys
from collections import Counter, deque

import numpy as np
from PIL import Image, ImageDraw, ImageFont

Point = tuple[int, int]  # (x, y), in source-image pixels
PALETTE = [(204, 125, 149), (130, 195, 196), (189, 118, 113),
           (152, 118, 194), (133, 137, 197), (215, 202, 144)]
BANDS = {"d65": (250, 204, 21), "d70": (249, 115, 22),
         "d75": (59, 130, 246), "d80": (239, 68, 68),
         "unreachable": (115, 115, 115)}
STEPS = ((1, 0), (-1, 0), (0, 1), (0, -1))


def neighbors(p: Point):
    x, y = p
    for dx, dy in STEPS:
        yield x + dx, y + dy


def band(depth: int | None) -> str:
    if depth is None:
        return "unreachable"
    if depth < 5:
        return "d65"
    if depth < 9:
        return "d70"
    if depth < 13:
        return "d75"
    return "d80"


def masks(rgb: np.ndarray, pink: tuple, blue: tuple) -> tuple:
    """Use all colored corridors for travel; distinguish pink from salmon."""
    values = rgb.astype(np.int32)
    palette = np.array([pink, blue, *PALETTE[2:]], dtype=np.int32)
    distances = ((values[:, :, None, :] - palette) ** 2).sum(axis=3)
    closest = distances.argmin(axis=2)
    # Dark scenery and walls are excluded; bright markers on a path remain floor.
    walk = (values.max(axis=2) > 85) & (values.sum(axis=2) > 270)
    # Pink has blue above green; salmon shading can be close in RGB distance.
    # Compare chroma direction with the requested pink, so custom colors work too.
    target = np.array(pink, dtype=np.int32)
    target_chroma = target - target.mean()
    chroma = values - values.mean(axis=2, keepdims=True)
    agreement = (chroma * target_chroma).sum(axis=2)
    norms = np.sqrt((chroma ** 2).sum(axis=2) * (target_chroma ** 2).sum())
    hue_matches = agreement > norms * 0.97
    pink_mask = walk & hue_matches & (closest == 0) & (distances[:, :, 0] <= 60 ** 2)
    blue_mask = walk & (closest == 1) & (distances[:, :, 1] <= 60 ** 2)
    kind = np.zeros(rgb.shape[:2], dtype=np.uint8)
    kind[pink_mask] = 1
    kind[blue_mask] = 2
    return walk, pink_mask, blue_mask, kind


def map_colored(rgb: np.ndarray, pink: tuple, blue: tuple) -> np.ndarray:
    """Pixels close to a corridor color. Player names are bright too, but not these colors."""
    palette = np.array([pink, blue, *PALETTE[2:]], dtype=np.int32)
    distances = ((rgb.astype(np.int32)[:, :, None, :] - palette) ** 2).sum(axis=3)
    return distances.min(axis=2) <= 45 ** 2


def runs(row: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    edges = np.diff(np.r_[False, row, False].astype(np.int8))
    return np.flatnonzero(edges == 1), np.flatnonzero(edges == -1)


def remove_specks(mask: np.ndarray, minimum_area: float) -> np.ndarray:
    """Discard tiny color-blending artifacts, not whole corridor-sized patches."""
    remaining = set((int(x), int(y)) for y, x in np.argwhere(mask))
    cleaned = np.zeros(mask.shape, dtype=bool)
    while remaining:
        seed = remaining.pop()
        component = [seed]
        queue = deque([seed])
        while queue:
            for q in neighbors(queue.popleft()):
                if q in remaining:
                    remaining.remove(q)
                    component.append(q)
                    queue.append(q)
        if len(component) >= minimum_area:
            for x, y in component:
                cleaned[y, x] = True
    return cleaned


def detect_axis(rows: np.ndarray) -> tuple[list[int], float]:
    """Find recurring narrow corridor centers, then fit a regular maze grid."""
    widths = Counter()
    for row in rows:
        starts, ends = runs(row)
        widths.update(int(w) for w in ends - starts if w >= 4)
    if not widths:
        raise ValueError("No corridors found. Use a clear, uncropped colored map.")
    width = widths.most_common(1)[0][0]
    centers = Counter()
    for row in rows:
        starts, ends = runs(row)
        for start, end in zip(starts, ends):
            if abs(int(end - start) - width) <= max(2, width * 0.12):
                centers[int(round((int(start) + int(end) - 1) / 2))] += 1
    clusters: list[list[int]] = []
    for position in sorted(centers):
        if clusters and position - clusters[-1][-1] <= max(2, width * 0.18):
            clusters[-1].append(position)
        else:
            clusters.append([position])
    positions = []
    for cluster in clusters:
        support = sum(centers[p] for p in cluster)
        if support >= max(5, len(rows) * 0.02):
            positions.append(sum(p * centers[p] for p in cluster) / support)
    if len(positions) < 3:
        raise ValueError("Cannot detect the grid. Supply --grid X Y and --origin X Y.")
    pitch = float(np.median(np.diff(positions)))
    origin = positions[0]
    for _ in range(3):
        indices = np.rint((np.array(positions) - origin) / pitch)
        good = np.abs(np.array(positions) - (origin + indices * pitch)) < pitch * 0.18
        if good.sum() < 3:
            raise ValueError("The map does not appear to have a regular, axis-aligned grid.")
        pitch, origin = np.polyfit(indices[good], np.array(positions)[good], 1)
    count = int(round((positions[-1] - origin) / pitch)) + 1
    return [int(round(origin + i * pitch)) for i in range(count)], float(pitch)


def corridor_graph(walk: np.ndarray, xs: list[int], ys: list[int], width: float,
                   colored: np.ndarray | None = None) -> dict[Point, set[Point]]:
    """Trace centerlines only along connected, visible, orthogonal corridors.

    colored: pixels in a corridor color (see map_colored).
    """
    if colored is None:
        colored = walk
    height, image_width = walk.shape
    side = int(width * 0.3)

    def open_spot(x: int, y: int) -> bool:
        return (1 <= x < image_width - 1 and 1 <= y < height - 1
                and walk[y - 1:y + 2, x - 1:x + 2].mean() >= 0.6)

    # Look around the center too: an icon (like the player dot) can cover it.
    nodes = {(x, y) for y in ys for x in xs
             if 0 <= x < image_width and 0 <= y < height
             and any(open_spot(x + dx, y + dy)
                     for dy in range(-side, side + 1) for dx in range(-side, side + 1))}
    graph: dict[Point, set[Point]] = {p: set() for p in nodes}
    max_gap = int(width * 0.4)

    def floor(x: int, y: int) -> bool:
        return 0 <= x < image_width and 0 <= y < height and bool(walk[y, x])

    along, across = int(width * 0.35), int(width * 0.5)

    def shows_floor(a: Point, b: Point) -> bool:
        # A player name can cross the wall between two cells, and its letters look
        # like floor. A real passage also shows some corridor color around them.
        cx, cy = (a[0] + b[0]) // 2, (a[1] + b[1]) // 2
        rx, ry = (along, across) if a[1] == b[1] else (across, along)
        middle = colored[max(0, cy - ry):cy + ry + 1, max(0, cx - rx):cx + rx + 1]
        return int(middle.sum()) >= middle.size * 0.08

    def join(points: list[Point]) -> None:
        for a, b in zip(points, points[1:]):
            graph.setdefault(a, set()).add(b)
            graph.setdefault(b, set()).add(a)

    for j, y in enumerate(ys):
        for i, x in enumerate(xs):
            if (x, y) not in nodes:
                continue
            candidates = []
            if i + 1 < len(xs):
                candidates.append((xs[i + 1], y))
            if j + 1 < len(ys):
                candidates.append((x, ys[j + 1]))
            for end in candidates:
                if end not in nodes or not shows_floor((x, y), end):
                    continue
                dx, dy = int(end[0] != x), int(end[1] != y)
                length = max(end[0] - x, end[1] - y)
                points = [(x + k * dx, y + k * dy) for k in range(length + 1)]
                # A wall (about one corridor width thick) blocks the connection.
                # Short gaps are player names or icons drawn over the floor.
                # An icon (like the player dot) can cover the middle of the floor,
                # so one open line beside the middle is enough. A wall blocks all.
                for offset in range(-side, side + 1):
                    gap = longest = 0
                    for px, py in points:
                        gap = 0 if floor(px + offset * dy, py + offset * dx) else gap + 1
                        longest = max(longest, gap)
                    if longest <= max_gap:
                        join(points)
                        break
    # Include the half-width of floor beyond a dead-end center.
    for p in list(graph):
        if len(graph[p]) != 1:
            continue
        q = next(iter(graph[p]))
        dx, dy = p[0] - q[0], p[1] - q[1]
        points = [p]
        for k in range(1, int(math.ceil(width / 2)) + 1):
            x, y = p[0] + dx * k, p[1] + dy * k
            if not (0 <= x < image_width and 0 <= y < height and walk[y, x]):
                break
            points.append((x, y))
        join(points)
    return graph


def partition_tiles(graph: dict, pink_mask: np.ndarray, blue_mask: np.ndarray,
                    xs: list[int], ys: list[int],
                    floor: np.ndarray | None = None) -> tuple[np.ndarray, list[dict]]:
    """One tile per maze cell: a junction plus half of each passage around it.

    Tile borders sit halfway between neighbouring junctions. Depth is the number
    of tiles walked from the nearest light-blue tile, only through connected floor.
    """
    height, width = pink_mask.shape
    ix = np.searchsorted((np.array(xs[1:]) + np.array(xs[:-1])) / 2, np.arange(width))
    iy = np.searchsorted((np.array(ys[1:]) + np.array(ys[:-1])) / 2, np.arange(height))
    cell = iy[:, None] * len(xs) + ix[None, :]
    size = len(xs) * len(ys)
    pink = np.bincount(cell[pink_mask], minlength=size)
    blue = np.bincount(cell[blue_mask], minlength=size)
    if floor is None:
        floor = pink_mask | blue_mask
    other = np.bincount(cell[floor], minlength=size) - pink - blue
    tile_of = {}
    tiles: list[dict] = []
    for y in ys:
        for x in xs:
            if (x, y) not in graph:
                continue
            c = int(iy[y]) * len(xs) + int(ix[x])
            # The cell takes its most common floor color, so a few pink-looking
            # pixels inside a red (salmon) or other corridor do not make a pink tile.
            kind = 1 if pink[c] > max(blue[c], other[c]) else 2 if blue[c] > other[c] else 0
            tile_of[c] = len(tiles)
            tiles.append({"kind": kind, "points": [(x, y)]})
    tile_map = np.full((height, width), -1, dtype=np.int32)
    for c, t in tile_of.items():
        tile_map[cell == c] = t
    adjacency = [set() for _ in tiles]
    for p, adjacent in graph.items():
        a = tile_map[p[1], p[0]]
        for q in adjacent:
            b = tile_map[q[1], q[0]]
            if a >= 0 and b >= 0 and a != b:
                adjacency[a].add(b)
                adjacency[b].add(a)
    depths: list[int | None] = [None] * len(tiles)
    queue = deque()
    for i, tile in enumerate(tiles):
        if tile["kind"] == 2:
            depths[i] = 0
            queue.append(i)
    if not queue:
        raise ValueError("No light-blue tiles were detected on the corridor grid.")
    while queue:
        a = queue.popleft()
        for b in sorted(adjacency[a]):
            if depths[b] is None:
                depths[b] = depths[a] + 1
                queue.append(b)
    for i, tile in enumerate(tiles):
        tile["depth"] = depths[i]
        tile["band"] = band(depths[i])
    return tile_map, tiles


MARGIN = 10


def map_region(rgb: np.ndarray) -> tuple[int, int, int, int]:
    """Box (x0, y0, x1, y1) of the black map panel inside a full game screenshot.

    The maze walls, background and colored corridors are one large connected
    area. Game UI around it (buttons, chat, item bar) sits on a lighter background.
    """
    step = max(1, min(rgb.shape[:2]) // 200)
    small = rgb[::step, ::step].astype(np.int32)
    brightness = small.sum(axis=2)
    # The map's own black is the most common very dark color. Game backgrounds
    # and shadows around the map are a little lighter than it.
    values, counts = np.unique(brightness[brightness < 40], return_counts=True)
    black = int(values[counts.argmax()]) if len(values) else 0
    # Corridors count too: a large glow on the map makes the walls under it
    # lighter than black, and the corridors still join those walls to the map.
    corridor = (small.max(axis=2) > 85) & (brightness > 270)
    dark = (brightness <= black + MARGIN) | corridor
    height, width = dark.shape
    seen = np.zeros_like(dark)
    areas = []
    for sy, sx in np.argwhere(dark):
        if seen[sy, sx]:
            continue
        seen[sy, sx] = True
        queue = deque([(int(sy), int(sx))])
        size, x0, y0, x1, y1 = 0, int(sx), int(sy), int(sx), int(sy)
        while queue:
            y, x = queue.popleft()
            size += 1
            x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
            for ny, nx in ((y + 1, x), (y - 1, x), (y, x + 1), (y, x - 1)):
                if 0 <= ny < height and 0 <= nx < width and dark[ny, nx] and not seen[ny, nx]:
                    seen[ny, nx] = True
                    queue.append((ny, nx))
        areas.append((size, x0, y0, x1 + 1, y1 + 1))
    if not areas:
        return 0, 0, rgb.shape[1], rgb.shape[0]
    # A glow on the map can split its dark area into pieces. Join a large piece
    # only when it touches the map and lines up with it along one side; dark
    # shadows elsewhere on the game screen do not.
    areas.sort(reverse=True)
    _, x0, y0, x1, y1 = areas[0]

    def lined_up(a0: int, a1: int, b0: int, b1: int) -> bool:
        return min(a1, b1) - max(a0, b0) >= (a1 - a0) * 0.8

    def touching(a0: int, a1: int, b0: int, b1: int) -> bool:
        return max(a0, b0) - min(a1, b1) <= 2

    joined = True
    while joined:
        joined = False
        for size, ax0, ay0, ax1, ay1 in areas[1:]:
            if size < areas[0][0] * 0.05 or (ax0 >= x0 and ay0 >= y0 and ax1 <= x1 and ay1 <= y1):
                continue
            if ((lined_up(ay0, ay1, y0, y1) and touching(ax0, ax1, x0, x1))
                    or (lined_up(ax0, ax1, x0, x1) and touching(ay0, ay1, y0, y1))):
                x0, y0, x1, y1 = min(x0, ax0), min(y0, ay0), max(x1, ax1), max(y1, ay1)
                joined = True
    full_h, full_w = rgb.shape[:2]
    box = (x0 * step, y0 * step, min(full_w, x1 * step), min(full_h, y1 * step))
    # A tiny dark area is not the map; keep the whole image then.
    if (box[2] - box[0]) * (box[3] - box[1]) < full_w * full_h * 0.1:
        return 0, 0, full_w, full_h
    return box


def analyze(image: Image.Image, *, pink=PALETTE[0], blue=PALETTE[1],
            grid=None, origin=None) -> dict:
    rgb = np.array(image.convert("RGB"))
    if grid is None:
        # Full game screenshots: work on the map panel only, not the game UI.
        x0, y0, x1, y1 = map_region(rgb)
        rgb = rgb[y0:y1, x0:x1]
        image = Image.fromarray(rgb)
    walk, pink_mask, blue_mask, kind = masks(rgb, pink, blue)
    if not pink_mask.any():
        raise ValueError("No bright-pink pixels found. Check the input or --pink.")
    if not blue_mask.any():
        raise ValueError("No light-blue pixels found. Check the input or --blue.")
    if grid is None:
        xs, pitch_x = detect_axis(walk)
        ys, pitch_y = detect_axis(walk.T)
    else:
        if origin is None:
            raise ValueError("--grid also requires --origin (first junction center).")
        pitch_x, pitch_y = grid
        xs = [int(round(x)) for x in np.arange(origin[0], image.width, pitch_x)]
        ys = [int(round(y)) for y in np.arange(origin[1], image.height, pitch_y)]
    width = (pitch_x + pitch_y) / 4
    raw_pink_pixels = int(pink_mask.sum())
    pink_mask = remove_specks(pink_mask, width ** 2 * 0.2)
    blue_mask = remove_specks(blue_mask, width ** 2 * 0.2)
    kind[:] = 0
    kind[pink_mask] = 1
    kind[blue_mask] = 2
    graph = corridor_graph(walk, xs, ys, width, map_colored(rgb, pink, blue))
    if not graph:
        raise ValueError("No corridor centerlines found. Check the detected grid.")
    tile_map, tiles = partition_tiles(graph, pink_mask, blue_mask, xs, ys, walk)
    is_pink = np.array([t["kind"] == 1 for t in tiles] + [False])
    labels = np.where(pink_mask & is_pink[tile_map], tile_map, -1).astype(np.int32)
    # Pink slivers inside a mostly light-blue cell join the pink tile they touch.
    queue = deque((int(x), int(y)) for y, x in np.argwhere(labels >= 0))
    while queue:
        p = queue.popleft()
        for x, y in neighbors(p):
            if 0 <= x < image.width and 0 <= y < image.height:
                if pink_mask[y, x] and labels[y, x] == -1:
                    labels[y, x] = labels[p[1], p[0]]
                    queue.append((x, y))
    pink_tiles = sorted(
        [(i, tile) for i, tile in enumerate(tiles) if tile["kind"] == 1],
        key=lambda item: min((p[1], p[0]) for p in item[1]["points"]),
    )
    if not pink_tiles:
        raise ValueError("Pink corridors did not intersect the detected grid.")
    counts = {key: 0 for key in BANDS}
    colored = rgb.copy()
    rows = []
    for number, (tile_id, tile) in enumerate(pink_tiles, 1):
        counts[tile["band"]] += 1
        colored[labels == tile_id] = BANDS[tile["band"]]
        points = tile["points"]
        mean_x = sum(p[0] for p in points) / len(points)
        mean_y = sum(p[1] for p in points) / len(points)
        center = min(points, key=lambda p: (p[0] - mean_x) ** 2 + (p[1] - mean_y) ** 2)
        rows.append({"tile": number, "depth": tile["depth"], "category": tile["band"],
                     "x": center[0], "y": center[1], "centerline_pixels": len(points)})
    # Pink-looking pixels left over here sit inside red or other non-pink cells
    # and do not touch a pink tile. They are noise, so they are left unchanged.
    stray = int((pink_mask & (labels == -1)).sum())
    summary = {
        "counts": counts, "total_pink_tiles": len(pink_tiles),
        "grid_pitch_pixels": [round(pitch_x, 3), round(pitch_y, 3)],
        "first_junction_center": [xs[0], ys[0]],
        "corridor_width_pixels": round(width, 3),
        "ignored_pink_speck_pixels": raw_pink_pixels - int(pink_mask.sum()) + stray,
        "method": "One tile per maze cell (junction plus half of each passage); multi-source tile-graph BFS.",
        "ranges": {"d65": "1-4", "d70": "5-8", "d75": "9-12", "d80": "13+"},
        "note": "Tile boundaries are estimated from the image.",
    }
    return {"colored": Image.fromarray(colored), "labels": labels,
            "rows": rows, "summary": summary, "graph": graph}


def numbered_image(result: dict) -> Image.Image:
    """The colored map with lines between tiles and each tile's depth on it.

    Depth is the number of tiles walked to the nearest light-blue tile. Small
    maps are drawn at twice their size so the numbers stay readable.
    """
    colored = np.array(result["colored"])
    labels = result["labels"]
    scale = 2 if max(labels.shape) <= 1600 else 1
    # A border pixel is where two different pink tiles meet.
    borders = np.zeros(labels.shape, dtype=bool)
    pink = labels >= 0
    vertical = (labels[:, 1:] != labels[:, :-1]) & pink[:, 1:] & pink[:, :-1]
    horizontal = (labels[1:, :] != labels[:-1, :]) & pink[1:, :] & pink[:-1, :]
    borders[:, 1:] |= vertical
    borders[1:, :] |= horizontal
    colored[borders] = (30, 30, 30)
    image = Image.fromarray(colored.repeat(scale, axis=0).repeat(scale, axis=1))
    width = result["summary"]["corridor_width_pixels"] * scale
    font = ImageFont.load_default(size=int(min(28, max(11, width * 0.55))))
    draw = ImageDraw.Draw(image)
    for row in result["rows"]:
        text = str(row["depth"]) if row["depth"] is not None else "?"
        draw.text((row["x"] * scale, row["y"] * scale), text, anchor="mm", font=font,
                  fill="white", stroke_width=max(1, int(width * 0.06)), stroke_fill="black")
    return image


def rgb_argument(text: str) -> tuple[int, int, int]:
    try:
        value = tuple(int(c) for c in text.split(","))
        if len(value) != 3 or not all(0 <= c <= 255 for c in value):
            raise ValueError
        return value
    except ValueError:
        raise argparse.ArgumentTypeError("Use three numbers from 0 to 255: R,G,B") from None


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", help="Input PNG/JPG map, or - to read it from standard input; never modified")
    parser.add_argument("--pink", type=rgb_argument, default=PALETTE[0], metavar="R,G,B")
    parser.add_argument("--blue", type=rgb_argument, default=PALETTE[1], metavar="R,G,B")
    parser.add_argument("--grid", type=float, nargs=2, metavar=("X_PITCH", "Y_PITCH"), help="Override junction spacing in pixels")
    parser.add_argument("--origin", type=float, nargs=2, metavar=("X", "Y"), help="Center of first grid junction, measured from top-left")
    args = parser.parse_args()
    if args.grid is not None and (args.origin is None or not all(math.isfinite(v) and v >= 4 for v in args.grid)):
        parser.error("--grid needs two pitches of at least 4 pixels and --origin X Y")
    if args.origin is not None and (args.grid is None or not all(math.isfinite(v) and v >= 0 for v in args.origin)):
        parser.error("--origin needs --grid and two nonnegative coordinates")
    # Nothing is written to disk: the result goes to standard output as JSON,
    # with the numbered, colored map as a base64 PNG.
    try:
        source = io.BytesIO(sys.stdin.buffer.read()) if args.image == "-" else args.image
        with Image.open(source) as image:
            result = analyze(image, pink=args.pink, blue=args.blue,
                             grid=args.grid, origin=args.origin)
    except (OSError, ValueError, Image.DecompressionBombError) as error:
        parser.exit(1, f"Error: {error}\n")
    png = io.BytesIO()
    numbered_image(result).save(png, format="PNG")
    print(json.dumps({"summary": result["summary"],
                      "image": base64.b64encode(png.getvalue()).decode("ascii")}))


if __name__ == "__main__":
    main()
