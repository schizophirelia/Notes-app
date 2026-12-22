"""Prints what fast-ink screenshots show (CI artifacts can't always be
fetched): how much red ink and pure black there is, and a small JPEG as
base64 on one line per shot."""
import base64
import io
import sys

from PIL import Image

for name in sys.argv[1:]:
    try:
        im = Image.open(name).convert("RGB")
    except Exception as e:  # noqa: BLE001
        print(f"SHOT {name}: {e}")
        continue
    w, h = im.size
    small = im.resize((w // 4, h // 4))
    px = small.load()
    sw, sh = small.size
    red = black = 0
    for y in range(sh):
        for x in range(sw):
            r, g, b = px[x, y]
            if r > 170 and g < 110 and b < 110:
                red += 1
            if r < 12 and g < 12 and b < 12:
                black += 1
    print(f"SHOT {name}: {w}x{h} red {red} black {black} of {sw * sh}")
    buf = io.BytesIO()
    small.save(buf, "JPEG", quality=70)
    print(f"SHOT_B64 {name} {base64.b64encode(buf.getvalue()).decode()}")
