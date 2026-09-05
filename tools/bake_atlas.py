#!/usr/bin/env python3
"""终端字形图集烘焙脚本（Canvas 渲染后端的资产生成器）。

把 rawfile/fonts/ 下的 CascadiaMono TTF 按终端格尺寸光栅化成
等宽网格图集（透明底、默认前景色字形）+ metrics.json，打进 rawfile/atlas/。
Canvas 后端对默认前景色字符直接 drawImage 图集字节，绕开 ctx.font 不吃
registerFont 字体的坑。
重要取舍（2026-08-31 真机教训）：初版烘白色字形 + 运行时 source-in 整图染色，
在真彩色终端主题下颜色数远超缓存上限，每帧重复全图合成直接打爆主线程
（整机卡死）。故改为按默认前景色烘焙、彩色字符由渲染器走 fillText 系统字体，
零运行时合成；前景色的精确着色留给 GPU 后端（shader 一行）。

网格约定（ArkTS 侧按同一约定取格）：
  index = charset.indexOf(ch); col = index % COLS; row = index // COLS
  srcRect = (col*cellW, row*cellH, cellW, cellH)

超采样：烘焙字号 = fontSize * SCALE（scale=3 对齐主流机型 DPR），
drawImage 缩到 1/3 时亚像素质量最好。

用法：
  tools/.venv-atlas/bin/python tools/bake_atlas.py
"""
import json
import math
import os

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.join(os.path.dirname(__file__), "..")
FONT_DIR = os.path.join(ROOT, "entry/src/main/resources/rawfile/fonts")
OUT_DIR = os.path.join(ROOT, "entry/src/main/resources/rawfile/atlas")

SCALE = 3
BASE_FONT_SIZE = 10          # 与 TerminalTheme.fontSize 一致
BASE_CELL_H = 13             # 与 TerminalTheme.cellHeight 一致（1.3x 行距）
FONT_PX = BASE_FONT_SIZE * SCALE
# 预染色图集：默认前景色 + ANSI 16 色（与 TerminalTheme.ansi16 逐字一致），
# 每色 × regular/bold 各一张，共 34 张静态 PNG。运行时零合成（初版 source-in
# 动态染色在真彩色主题下打爆主线程，已弃）；256 色/truecolor 由渲染器
# fillText 系统字体回退。文件名规律：atlas-{r|b}-{key}.png。
FILL_COLORS = {
    'default': (204, 204, 204, 255),
    '0': (0, 0, 0, 255),
    '1': (205, 49, 49, 255),
    '2': (13, 188, 121, 255),
    '3': (229, 229, 16, 255),
    '4': (36, 114, 200, 255),
    '5': (188, 63, 188, 255),
    '6': (17, 168, 205, 255),
    '7': (229, 229, 229, 255),
    '8': (102, 102, 102, 255),
    '9': (241, 76, 76, 255),
    '10': (35, 209, 139, 255),
    '11': (245, 245, 67, 255),
    '12': (59, 142, 234, 255),
    '13': (214, 112, 214, 255),
    '14': (41, 184, 219, 255),
    '15': (255, 255, 255, 255),
}
CELL_W = None                # 由字体 advance 实测定
CELL_H = BASE_CELL_H * SCALE
COLS = 32                    # 图集每行格数

RANGES = [
    (0x20, 0x7E),    # ASCII 可见区（含空格占位）
    (0xA0, 0xFF),    # Latin-1 补充
    (0x2500, 0x257F),  # Box Drawing（vim/htop/tmux 边框）
    (0x2580, 0x259F),  # Block Elements（进度条）
    (0x2190, 0x2193),  # ← ↑ → ↓
    (0x2026, 0x2026),  # …
    (0x221A, 0x221A),  # √
    (0x221E, 0x221E),  # ∞
    (0x2260, 0x2260),  # ≠
    (0x2264, 0x2265),  # ≤ ≥
]


def build_charset(font: ImageFont.FreeTypeFont) -> list[str]:
    chars: list[str] = []
    for lo, hi in RANGES:
        for cp in range(lo, hi + 1):
            ch = chr(cp)
            # 无字形（.notdef/豆腐）的字符不收，运行时走 fillText 回退。
            if font.getmask(ch).getbbox() is None:
                continue
            chars.append(ch)
    return chars


def bake(font_path: str, chars: list[str], out_path: str, fill: tuple) -> int:
    font = ImageFont.truetype(font_path, FONT_PX)
    rows = math.ceil(len(chars) / COLS)
    img = Image.new("RGBA", (COLS * CELL_W, rows * CELL_H), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    ascent, descent = font.getmetrics()
    # 基线：格内垂直居中（放不下时贴底）。
    free = CELL_H - ascent - descent
    baseline = (free // 2 if free > 0 else 0) + ascent
    for i, ch in enumerate(chars):
        x = (i % COLS) * CELL_W
        y = (i // COLS) * CELL_H
        draw.text((x, y + baseline), ch, font=font,
                  fill=fill, anchor="ls")
    img.save(out_path, "PNG")
    return len(chars)


def main() -> None:
    regular_path = os.path.join(FONT_DIR, "CascadiaMono-Regular.ttf")
    bold_path = os.path.join(FONT_DIR, "CascadiaMono-Bold.ttf")

    probe = ImageFont.truetype(regular_path, FONT_PX)
    global CELL_W
    CELL_W = round(probe.getlength("M"))
    assert CELL_W > 0, "字体 advance 度量为 0，字体文件异常"

    os.makedirs(OUT_DIR, exist_ok=True)

    # Regular/Bold 取字形交集，保证各色图集同布局同尺寸（metrics 只需一份）。
    regular_chars = build_charset(ImageFont.truetype(regular_path, FONT_PX))
    bold_chars = build_charset(ImageFont.truetype(bold_path, FONT_PX))
    charset = [c for c in regular_chars if c in set(bold_chars)]

    for key, rgba in FILL_COLORS.items():
        for weight, fpath in (("r", regular_path), ("b", bold_path)):
            bake(fpath, charset, os.path.join(OUT_DIR, f"atlas-{weight}-{key}.png"), rgba)

    metrics = {
        "scale": SCALE,
        "fontSize": BASE_FONT_SIZE,
        "cellWidth": CELL_W,
        "cellHeight": CELL_H,
        "cols": COLS,
        "count": len(charset),
        "charset": "".join(charset),
        "colorKeys": list(FILL_COLORS.keys()),
    }
    with open(os.path.join(OUT_DIR, "metrics.json"), "w", encoding="utf-8") as f:
        json.dump(metrics, f, ensure_ascii=False)

    print(f"charset={len(charset)} cell={CELL_W}x{CELL_H} "
          f"atlases={len(FILL_COLORS) * 2}")
    print("out:", os.path.abspath(OUT_DIR))


if __name__ == "__main__":
    main()
