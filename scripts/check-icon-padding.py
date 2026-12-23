"""Checks that an .icns has the margin macOS icons have (Apple's grid: 824 of 1024 px, 80.5%).

    python3 -I scripts/check-icon-padding.py AppIcon.icns

The Game Mode bundle and the Mac driver (patches/winemac-app-icon.patch) show the app's icon as the
game's, and macOS adds no margin of its own there: one that fills its canvas looks larger than every
other app's. Measures the opaque part of the largest PNG in the file and exits non-zero if its width
or height is not 78 to 86% of the canvas.
"""
import struct
import sys
import zlib

LOW, HIGH = 0.78, 0.86
PNG = b"\x89PNG\r\n\x1a\n"


def largest_png(data):
    if data[:4] != b"icns":
        sys.exit("not an .icns file")
    best, pos = None, 8
    while pos + 8 <= len(data):
        size = struct.unpack(">I", data[pos + 4:pos + 8])[0]
        if size < 8:
            sys.exit("broken .icns file")
        image = data[pos + 8:pos + size]
        if image[:8] == PNG:
            width = struct.unpack(">I", image[16:20])[0]
            if best is None or width > best[0]:
                best = (width, image)
        pos += size
    if best is None:
        sys.exit("no PNG in the .icns file")
    return best[1]


def alpha_rows(png):
    """The rows of a non-interlaced RGBA PNG's alpha channel, 0 to 255."""
    width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", png[16:29])
    if color != 6 or depth not in (8, 16) or interlace:
        sys.exit(f"the icon is no plain RGBA PNG (color type {color}, depth {depth}, interlace {interlace})")
    packed, pos = b"", 8
    while pos < len(png):
        size = struct.unpack(">I", png[pos:pos + 4])[0]
        if png[pos + 4:pos + 8] == b"IDAT":
            packed += png[pos + 8:pos + 8 + size]
        pos += size + 12
    raw = zlib.decompress(packed)
    step = depth // 2   # bytes per pixel; a sample's first byte is its high one
    stride = width * step
    previous, rows = bytearray(stride), []
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            a = line[i - step] if i >= step else 0
            b = previous[i]
            c = previous[i - step] if i >= step else 0
            if kind == 1:
                line[i] = (line[i] + a) & 255
            elif kind == 2:
                line[i] = (line[i] + b) & 255
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif kind == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line[3 * step // 4::step])
        previous = line
    return rows


def main():
    with open(sys.argv[1], "rb") as f:
        rows = alpha_rows(largest_png(f.read()))
    size = len(rows)
    ys = [y for y, row in enumerate(rows) if max(row) >= 128]
    xs = [x for x in range(len(rows[0])) if any(row[x] >= 128 for row in rows)]
    if not ys:
        sys.exit("the icon is empty")
    width, height = (xs[-1] - xs[0] + 1) / len(rows[0]), (ys[-1] - ys[0] + 1) / size
    print(f"{sys.argv[1]}: {size} px, opaque part {width:.1%} x {height:.1%}")
    if not (LOW <= width <= HIGH and LOW <= height <= HIGH):
        sys.exit(f"the icon's margin is not macOS's ({LOW:.0%} to {HIGH:.0%} opaque)")


if __name__ == "__main__":
    main()
