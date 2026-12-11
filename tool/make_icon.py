"""Draws the Notes app launcher icon (notebook + pen) and writes every
Android / iOS size. Run: python3 make_icon.py <flutter project dir>"""
import sys, os, math, json
from PIL import Image, ImageDraw, ImageFilter

proj = sys.argv[1]
S = 4096  # supersampled canvas

def gradient(size):
    a, b = (0x5B, 0x6C, 0xE0), (0x8A, 0x5C, 0xD6)
    g = Image.new('RGB', (size, size))
    px = g.load()
    for y in range(size):
        for x in range(size):
            t = (x + y) / (2 * size - 2)
            px[x, y] = tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))
    return g

def mark(size, scale=1.0):
    """Transparent layer with the notebook + pen, centred, `scale` of size."""
    L = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(L)
    u = size * scale / 100.0
    cx, cy = size / 2, size / 2
    def P(x, y): return (cx + x * u, cy + y * u)
    # soft shadow under the notebook
    sh = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(sh).rounded_rectangle([*P(-30, -36), *P(32, 42)], radius=8 * u, fill=(30, 20, 80, 110))
    sh = sh.filter(ImageFilter.GaussianBlur(4 * u))
    L.alpha_composite(sh)
    # notebook
    d.rounded_rectangle([*P(-32, -40), *P(30, 38)], radius=7 * u, fill=(255, 255, 255, 255))
    d.rounded_rectangle([*P(-32, -40), *P(-19, 38)], radius=7 * u, fill=(0xE8, 0xEA, 0xFB, 255))
    d.rectangle([*P(-24, -40), *P(-19, 38)], fill=(0xE8, 0xEA, 0xFB, 255))
    # binding rings
    for y in (-28, -14, 0, 14, 28):
        d.rounded_rectangle([*P(-37, y - 2.6), *P(-21, y + 2.6)], radius=2.6 * u, fill=(0x3A, 0x41, 0x52, 255))
    # ruled lines
    for y in (-22, -10, 2, 14, 26):
        d.rounded_rectangle([*P(-12, y - 1.1), *P(22, y + 1.1)], radius=1.1 * u, fill=(0xD9, 0xDC, 0xF2, 255))
    # handwritten squiggle in ink
    pts = []
    for i in range(0, 61):
        t = i / 60
        x = -12 + 30 * t
        y = -22 - 4.5 * math.sin(t * math.pi * 3.2) * (1 - 0.3 * t)
        pts.append(P(x, y))
    d.line(pts, fill=(0x5B, 0x6C, 0xE0, 255), width=round(3.2 * u), joint='curve')
    # highlighter swipe
    d.rounded_rectangle([*P(-12, -3), *P(14, 7)], radius=2 * u, fill=(0xFF, 0xE3, 0x70, 255))
    d.rounded_rectangle([*P(-12, 0.9), *P(16, 3.1)], radius=1.1 * u, fill=(0xD9, 0xDC, 0xF2, 255))
    # pen, laid diagonally across the lower right
    pen = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    pd = ImageDraw.Draw(pen)
    pd.rounded_rectangle([*P(-5.5, -40), *P(5.5, 18)], radius=5.5 * u, fill=(0x2F, 0x36, 0x47, 255))
    pd.rectangle([*P(-5.5, -40 + 5.5), *P(5.5, -26)], fill=(0xFF, 0x9F, 0x43, 255))
    pd.rounded_rectangle([*P(-5.5, -40), *P(5.5, -30)], radius=5.5 * u, fill=(0xFF, 0x9F, 0x43, 255))
    pd.rectangle([*P(-5.5, 10), *P(5.5, 18)], fill=(0xFF, 0x9F, 0x43, 255))
    pd.polygon([P(-5.5, 18), P(5.5, 18), P(0.8, 32), P(-0.8, 32)], fill=(0xDF, 0xE3, 0xEC, 255))
    pd.polygon([P(-2.4, 25), P(2.4, 25), P(0.8, 32), P(-0.8, 32)], fill=(0x2F, 0x36, 0x47, 255))
    pd.rectangle([*P(-3.4, -24), *P(-1.6, 6)], fill=(255, 255, 255, 60))
    pen = pen.rotate(-38, resample=Image.BICUBIC, center=P(0, 32))  # pivot at the nib
    pen = pen.transform(pen.size, Image.AFFINE, (1, 0, -12 * u, 0, 1, -14 * u), resample=Image.BICUBIC)
    psh = Image.new('RGBA', pen.size, (0, 0, 0, 0))
    psh.putalpha(pen.getchannel('A').point(lambda a: a * 0.35))
    psh = psh.filter(ImageFilter.GaussianBlur(3 * u))
    L.alpha_composite(psh, (round(1.5 * u), round(3 * u)))
    L.alpha_composite(pen)
    return L

def save(img, path, px):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.resize((px, px), Image.LANCZOS).save(path)

bg = gradient(1024).resize((S, S), Image.BICUBIC).convert('RGBA')
full = bg.copy(); full.alpha_composite(mark(S, 0.82))
square = full.convert('RGB')  # iOS: no alpha, the OS rounds corners
# Legacy Android icon: rounded square with transparent corners
mask = Image.new('L', (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([0, 0, S - 1, S - 1], radius=S * 0.22, fill=255)
legacy = full.copy(); legacy.putalpha(mask)
# Adaptive icon layers (108dp, keep the mark inside the 66dp safe circle)
fg = mark(S, 0.82 * 66 / 108 * 1.36)

res = os.path.join(proj, 'android/app/src/main/res')
for name, mul in [('mdpi', 1), ('hdpi', 1.5), ('xhdpi', 2), ('xxhdpi', 3), ('xxxhdpi', 4)]:
    save(legacy, f'{res}/mipmap-{name}/ic_launcher.png', round(48 * mul))
    save(fg, f'{res}/mipmap-{name}/ic_launcher_foreground.png', round(108 * mul))
    save(bg, f'{res}/mipmap-{name}/ic_launcher_background.png', round(108 * mul))
os.makedirs(f'{res}/mipmap-anydpi-v26', exist_ok=True)
open(f'{res}/mipmap-anydpi-v26/ic_launcher.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
''')
ios = os.path.join(proj, 'ios/Runner/Assets.xcassets/AppIcon.appiconset')
for im in json.load(open(f'{ios}/Contents.json'))['images']:
    pt = float(im['size'].split('x')[0]); sc = int(im['scale'][0])
    save(square, f"{ios}/{im['filename']}", round(pt * sc))
save(legacy, os.path.join(proj, 'preview/out/app_icon.png'), 512)
print('ok')
