# /// script
# requires-python = ">=3.9"
# dependencies = ["pillow>=10"]
# ///
"""Generate scripts/assets/nvitop-ui.ico - a GPU chip with an amber utilization
pulse, full-bleed, with multiple embedded sizes (16/24/32/48/64/128/256).

Run with:  uv run --script scripts/make-icon.py
Drawn at 8x then downscaled, so the small (tray) sizes stay crisp.

Design intent: a cyan chip outline (deliberately NOT NVIDIA green) with a bold
amber ECG-style pulse on a dark inner panel. Full-bleed so it fills the tray
slot rather than reading as a small glyph on a dark square.
"""
from pathlib import Path

from PIL import Image, ImageDraw

SCALE = 8
S = 256 * SCALE                       # supersampled canvas edge

CYAN  = (34, 211, 238, 255)          # chip outline + pins (distinct from NVIDIA green)
AMBER = (251, 191, 36, 255)          # the utilization pulse
INK   = (20, 22, 27, 235)            # dark inner panel so the pulse pops on any bg

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)

m = 30 * SCALE                        # tight margin -> fills the frame
ow = 22 * SCALE                       # chip outline weight
radius = 30 * SCALE

# Pins: 2 per side, thick and well separated so they survive downscaling to 16px.
pin_len = 20 * SCALE
pin_w = 20 * SCALE
for frac in (0.36, 0.64):
    p = S * frac
    d.line([(p, m - pin_len), (p, m + 2 * SCALE)], fill=CYAN, width=pin_w)            # top
    d.line([(p, S - m - 2 * SCALE), (p, S - m + pin_len)], fill=CYAN, width=pin_w)    # bottom
    d.line([(m - pin_len, p), (m + 2 * SCALE, p)], fill=CYAN, width=pin_w)            # left
    d.line([(S - m - 2 * SCALE, p), (S - m + pin_len, p)], fill=CYAN, width=pin_w)    # right

# Chip body: dark fill + bold cyan outline.
d.rounded_rectangle([m, m, S - m, S - m], radius=radius, fill=INK, outline=CYAN, width=ow)

# Pulse (ECG/QRS): bold amber, one tall spike. Simple shape = legible when tiny.
il, ir = m + 26 * SCALE, S - m - 26 * SCALE
my = S / 2
w = ir - il
amp = 60 * SCALE
pts = [
    (il, my),
    (il + w * 0.30, my),
    (il + w * 0.44, my - amp),
    (il + w * 0.58, my + amp * 0.62),
    (il + w * 0.70, my),
    (ir, my),
]
d.line(pts, fill=AMBER, width=20 * SCALE, joint="curve")

out_dir = Path(__file__).parent / "assets"
out_dir.mkdir(parents=True, exist_ok=True)
out = out_dir / "nvitop-ui.ico"

icon = img.resize((256, 256), Image.LANCZOS)
icon.save(out, sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print(f"wrote {out}")
