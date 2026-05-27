#!/usr/bin/env python3
"""Generate Dublin Live app icon (512x512 PNG) using only Python stdlib."""
import struct, zlib, os, math

S = 512
buf = bytearray(S * S * 3)  # RGB flat buffer

def px(x, y, r, g, b):
    if 0 <= x < S and 0 <= y < S:
        i = (y * S + x) * 3
        buf[i] = r; buf[i+1] = g; buf[i+2] = b

def fill_rect(x1, y1, x2, y2, r, g, b):
    for row in range(max(0, y1), min(S, y2)):
        for col in range(max(0, x1), min(S, x2)):
            px(col, row, r, g, b)

def fill_circle(cx, cy, radius, r, g, b):
    r2 = radius * radius
    for row in range(max(0, cy - radius), min(S, cy + radius + 1)):
        for col in range(max(0, cx - radius), min(S, cx + radius + 1)):
            if (col - cx) * (col - cx) + (row - cy) * (row - cy) <= r2:
                px(col, row, r, g, b)

def fill_rounded_rect(x1, y1, x2, y2, rad, r, g, b):
    fill_rect(x1 + rad, y1, x2 - rad, y2, r, g, b)
    fill_rect(x1, y1 + rad, x2, y2 - rad, r, g, b)
    for cx, cy in [(x1+rad, y1+rad), (x2-rad, y1+rad),
                   (x1+rad, y2-rad), (x2-rad, y2-rad)]:
        fill_circle(cx, cy, rad, r, g, b)

c = S // 2  # center

# ── 1. Dark background ──────────────────────────────────────────────────────
fill_rect(0, 0, S, S, 0x0D, 0x11, 0x17)

# ── 2. Primary blue rounded square (main icon body) ─────────────────────────
pad = int(S * 0.04)
corner = int(S * 0.22)
fill_rounded_rect(pad, pad, S - pad, S - pad, corner,
                  0x00, 0x3D, 0x7A)

# ── 3. White badge circle (route badge style) ───────────────────────────────
badge_r = int(S * 0.33)
badge_cx = int(S * 0.45)
badge_cy = int(S * 0.48)
fill_circle(badge_cx, badge_cy, badge_r, 0xFF, 0xFF, 0xFF)

# ── 4. Bus body (dark blue on white badge) ──────────────────────────────────
bus_w  = int(S * 0.25)
bus_h  = int(S * 0.10)
bus_y1 = badge_cy - bus_h // 2
bus_y2 = badge_cy + bus_h // 2
bus_x1 = badge_cx - bus_w // 2
bus_x2 = badge_cx + bus_w // 2
fill_rounded_rect(bus_x1, bus_y1, bus_x2, bus_y2, int(S * 0.015),
                  0x00, 0x3D, 0x7A)

# ── 5. Bus windows (white on dark blue body) ────────────────────────────────
ww = int(S * 0.04)
wh = int(S * 0.05)
wy1 = bus_y1 + int(S * 0.015)
wy2 = wy1 + wh
for wc_x in [badge_cx - int(S*0.085), badge_cx, badge_cx + int(S*0.085)]:
    fill_rounded_rect(wc_x - ww // 2, wy1, wc_x + ww // 2, wy2,
                      int(S * 0.008), 0xFF, 0xFF, 0xFF)

# ── 6. Wheels (very dark circles) ───────────────────────────────────────────
wheel_r = int(S * 0.028)
wheel_y = bus_y2 - int(S * 0.005)
for wx in [badge_cx - int(S * 0.09), badge_cx + int(S * 0.09)]:
    fill_circle(wx, wheel_y, wheel_r, 0x10, 0x10, 0x10)
    fill_circle(wx, wheel_y, int(wheel_r * 0.5), 0x33, 0x33, 0x33)

# ── 7. Small text: "DL" above bus ───────────────────────────────────────────
label_y = badge_cy - int(S * 0.14)
label_x = badge_cx - int(S * 0.06)
dot_gap = int(S * 0.015)
dot_r2 = int(S * 0.015)
# "D" — 5 dots in a D shape, "L" — 4 dots in an L shape
# (just two colored pips representing the initials)
fill_circle(label_x, label_y, int(S * 0.025), 0x00, 0x3D, 0x7A)
fill_circle(label_x + int(S * 0.07), label_y, int(S * 0.025), 0x00, 0x3D, 0x7A)

# ── 8. Green live indicator dot ─────────────────────────────────────────────
dot_cx = int(S * 0.77)
dot_cy = int(S * 0.25)
dot_r  = int(S * 0.085)
# White border
fill_circle(dot_cx, dot_cy, dot_r, 0xFF, 0xFF, 0xFF)
# Green fill
fill_circle(dot_cx, dot_cy, int(dot_r * 0.77), 0x00, 0x84, 0x3D)
# White inner dot (pulsing effect)
fill_circle(dot_cx, dot_cy, int(dot_r * 0.32), 0xFF, 0xFF, 0xFF)

# ── Write PNG ────────────────────────────────────────────────────────────────
def make_chunk(tag, data):
    payload = tag + data
    return (struct.pack('>I', len(data))
            + payload
            + struct.pack('>I', zlib.crc32(payload) & 0xFFFFFFFF))

raw_rows = b''
for row in range(S):
    raw_rows += b'\x00'  # filter = None
    raw_rows += bytes(buf[row * S * 3 : (row + 1) * S * 3])

png_bytes = (
    b'\x89PNG\r\n\x1a\n'
    + make_chunk(b'IHDR', struct.pack('>IIBBBBB', S, S, 8, 2, 0, 0, 0))
    + make_chunk(b'IDAT', zlib.compress(raw_rows, 9))
    + make_chunk(b'IEND', b'')
)

out_path = os.path.join(os.path.dirname(__file__), '..', 'assets', 'icon.png')
with open(out_path, 'wb') as f:
    f.write(png_bytes)

print(f'Generated assets/icon.png  ({len(png_bytes):,} bytes)')
