#!/usr/bin/env python3

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter


ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "assets"
ICONSET = ROOT / "build" / "MacDirStat.iconset"


def rounded_rect(draw, box, radius, fill):
    draw.rounded_rectangle(box, radius=radius, fill=fill)


def create_icon(size=1024):
    scale = 4
    image = Image.new("RGBA", (size * scale, size * scale), (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)

    def b(values):
        return tuple(int(value * scale) for value in values)

    # Soft macOS-style shadow.
    shadow = Image.new("RGBA", image.size, (0, 0, 0, 0))
    shadow_draw = ImageDraw.Draw(shadow)
    rounded_rect(shadow_draw, b((112, 112, 912, 912)), b((178,))[0], (0, 0, 0, 115))
    shadow = shadow.filter(ImageFilter.GaussianBlur(b((34,))[0]))
    image.alpha_composite(shadow, dest=b((0, 18)))

    # Deep graphite-blue squircle.
    mask = Image.new("L", image.size, 0)
    mask_draw = ImageDraw.Draw(mask)
    rounded_rect(mask_draw, b((102, 102, 922, 922)), b((178,))[0], 255)

    base = Image.new("RGBA", image.size)
    base_draw = ImageDraw.Draw(base)
    for y in range(102 * scale, 922 * scale):
        ratio = (y - 102 * scale) / (820 * scale)
        color = (
            int(29 + 12 * ratio),
            int(42 + 18 * ratio),
            int(67 + 19 * ratio),
            255,
        )
        base_draw.line((102 * scale, y, 922 * scale, y), fill=color)
    base.putalpha(mask)
    image.alpha_composite(base)
    draw = ImageDraw.Draw(image)

    # Subtle border highlight.
    draw.rounded_rectangle(b((102, 102, 922, 922)), radius=b((178,))[0],
                           outline=(255, 255, 255, 48), width=b((5,))[0])

    # Folder back.
    folder = [
        (212, 342, 812, 755),
    ]
    draw.polygon([
        b((232, 352)),
        b((232, 300)),
        b((402, 300)),
        b((466, 352)),
        b((788, 352)),
        b((812, 378)),
        b((812, 755)),
        b((212, 755)),
        b((212, 378)),
    ], fill=(90, 125, 163, 255))
    draw.rounded_rectangle(b((212, 352, 812, 755)), radius=b((44,))[0],
                           fill=(104, 145, 188, 255))

    # Folder front panel with a slight warm tint.
    draw.rounded_rectangle(b((198, 398, 826, 776)), radius=b((48,))[0],
                           fill=(232, 238, 242, 255),
                           outline=(255, 255, 255, 220), width=b((7,))[0])

    # Treemap window.
    inset = b((236, 436, 788, 738))
    draw.rounded_rectangle(inset, radius=b((24,))[0], fill=(24, 34, 49, 255))

    # Pixel-like, high-contrast tile layout.
    tiles = [
        ((252, 452, 506, 594), (74, 175, 255, 255)),
        ((252, 608, 506, 722), (255, 172, 66, 255)),
        ((520, 452, 632, 594), (67, 196, 146, 255)),
        ((646, 452, 772, 594), (242, 92, 112, 255)),
        ((520, 608, 626, 722), (137, 105, 232, 255)),
        ((640, 608, 772, 722), (89, 201, 224, 255)),
    ]
    gap = b((10,))[0]
    for box, color in tiles:
        scaled = b(box)
        draw.rounded_rectangle(
            (scaled[0] + gap // 2, scaled[1] + gap // 2,
             scaled[2] - gap // 2, scaled[3] - gap // 2),
            radius=b((12,))[0],
            fill=color,
        )

    # White size histogram line: a restrained disk-usage motif.
    chart = [(278, 818), (360, 792), (442, 806), (524, 768),
             (606, 782), (688, 746), (770, 758)]
    draw.line([b(point) for point in chart], fill=(255, 255, 255, 230),
              width=b((12,))[0], joint="curve")
    for x, y in chart:
        cx, cy = b((x, y))
        r = b((9,))[0]
        draw.ellipse((cx-r, cy-r, cx+r, cy+r), fill=(255, 255, 255, 255))

    # Downsample for clean antialiasing.
    return image.resize((size, size), Image.Resampling.LANCZOS)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    ICONSET.mkdir(parents=True, exist_ok=True)

    icon = create_icon()
    icon.save(OUT / "MacDirStatIcon.png")

    sizes = {
        "icon_16x16.png": 16,
        "icon_16x16@2x.png": 32,
        "icon_32x32.png": 32,
        "icon_32x32@2x.png": 64,
        "icon_128x128.png": 128,
        "icon_128x128@2x.png": 256,
        "icon_256x256.png": 256,
        "icon_256x256@2x.png": 512,
        "icon_512x512.png": 512,
        "icon_512x512@2x.png": 1024,
    }
    for name, size in sizes.items():
        icon.resize((size, size), Image.Resampling.LANCZOS).save(ICONSET / name)

    print(OUT / "MacDirStatIcon.png")
    print(ICONSET)


if __name__ == "__main__":
    main()
