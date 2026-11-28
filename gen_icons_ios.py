#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 iOS AppIcon（Assets.xcassets/AppIcon.appiconset）
图形与安卓版一致：纯黑底 + 白色「劭」字 + 底部钢琴键盘（白键长条 + 黑键短块）。
iOS 图标不能带 alpha，且系统自动切圆角，所以直接输出无圆角方图。
"""
import json
import os
from PIL import Image, ImageDraw, ImageFont

FONT = "C:/Windows/Fonts/simhei.ttf"
ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "ShaoXiPiano", "Assets.xcassets", "AppIcon.appiconset")

# (size_px, idiom, scale, filename)
SPECS = [
    (20, "ipad", "1x", "icon-ipad-20.png"),
    (40, "ipad", "2x", "icon-ipad-20@2x.png"),
    (29, "ipad", "1x", "icon-ipad-29.png"),
    (58, "ipad", "2x", "icon-ipad-29@2x.png"),
    (40, "ipad", "1x", "icon-ipad-40.png"),
    (80, "ipad", "2x", "icon-ipad-40@2x.png"),
    (76, "ipad", "1x", "icon-ipad-76.png"),
    (152, "ipad", "2x", "icon-ipad-76@2x.png"),
    (167, "ipad", "2x", "icon-ipad-83.5@2x.png"),
    (40, "iphone", "2x", "icon-iphone-20@2x.png"),
    (60, "iphone", "3x", "icon-iphone-20@3x.png"),
    (58, "iphone", "2x", "icon-iphone-29@2x.png"),
    (87, "iphone", "3x", "icon-iphone-29@3x.png"),
    (80, "iphone", "2x", "icon-iphone-40@2x.png"),
    (120, "iphone", "3x", "icon-iphone-40@3x.png"),
    (120, "iphone", "2x", "icon-iphone-60@2x.png"),
    (180, "iphone", "3x", "icon-iphone-60@3x.png"),
    (1024, "ios-marketing", "1x", "icon-1024.png"),
]


def draw(size):
    img = Image.new("RGB", (size, size), (0, 0, 0))
    d = ImageDraw.Draw(img)
    W = H = size

    # 白色「劭」字，居中偏上
    f = ImageFont.truetype(FONT, int(size * 0.60))
    text = "劭"
    bb = d.textbbox((0, 0), text, font=f)
    tw, th = bb[2] - bb[0], bb[3] - bb[1]
    tx = W / 2.0 - tw / 2.0 - bb[0]
    ty = H * 0.37 - th / 2.0 - bb[1]
    d.text((tx, ty), text, font=f, fill=(255, 255, 255))

    # 底部钢琴键盘
    top = H * 0.78
    bottom = H * 0.965
    d.rectangle([0, top, W, bottom], fill=(255, 255, 255))
    nb = 7
    gap = W / (nb + 1)
    bw = gap * 0.50
    bh = (bottom - top) * 0.62
    for i in range(1, nb + 1):
        cxk = gap * i
        d.rectangle([cxk - bw / 2.0, top, cxk + bw / 2.0, top + bh], fill=(0, 0, 0))
    return img


def main():
    # 字体自检
    t = ImageFont.truetype(FONT, 40)
    bb = ImageDraw.Draw(Image.new("RGB", (64, 64))).textbbox((0, 0), "劭", font=t)
    assert bb[2] - bb[0] > 0, "字体无法渲染「劭」"

    os.makedirs(OUT, exist_ok=True)
    made = {}
    for px, idiom, scale, fname in SPECS:
        if px not in made:
            made[px] = draw(px)
        made[px].save(os.path.join(OUT, fname), "PNG")

    contents = {"images": []}
    for px, idiom, scale, fname in SPECS:
        mult = {"1x": 1, "2x": 2, "3x": 3}[scale]
        logical = px // mult
        contents["images"].append({
            "size": f"{logical}x{logical}",
            "idiom": idiom,
            "filename": fname,
            "scale": scale,
        })
    contents["info"] = {"version": 1, "author": "xcode"}
    with open(os.path.join(OUT, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(contents, f, ensure_ascii=False, indent=2)

    print(f"[ok] {len(SPECS)} icons -> {OUT}")


if __name__ == "__main__":
    main()
