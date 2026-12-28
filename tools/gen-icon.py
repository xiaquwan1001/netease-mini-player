#!/usr/bin/env python3
"""生成 Android、Linux、Windows、iOS 和 macOS 的应用图标。

Apple 图标
    macOS 和其他桌面端共用留白圆角图标。iOS 由系统裁圆角, 输出满幅渐变的 RGB PNG,
    不带 alpha。两套 AppIcon.appiconset 的槽位和图片同源生成, 防止漏掉尺寸或设备类型。

图形来源与许可(重要)
    图形是本次**原创几何**: 圆角方形底 + 八分音符(双符头 + 双符干 + 斜符梁),
    全部由本脚本用 PIL 图元现画(渐变底、圆角遮罩、椭圆符头、圆头粗线符干、
    四边形符梁), 不引用任何第三方图片、不贴任何字体图标 ⇒ 属于项目自有资产,
    按 CC0 口径释放, **THIRD_PARTY_NOTICES.md 不需要新增条目**。

为什么自绘几何, 而不是 Material 图标字体
    · 无字体依赖: 走 MaterialIcons 要把字形栅格化进产物(或运行时依赖字体),
      既引入 Google Fonts 的 Apache-2.0 + OFL 归属, 又让"图标长什么样"取决于
      字体版本 —— 换字体 = 悄悄换 logo, 还得往 THIRD_PARTY_NOTICES 加条目。
    · 可复现: 本脚本是纯函数(尺寸 → 像素), 不读任何外部资源;同一份源码产出
      同一份字节(见 --check), 图标改动在 review 时就是「一段形状代码的 diff」。
    · 小尺寸可控: 16/48px 下的粗细、留白、符梁斜度是直接写的常量,
      不依赖字体 hinting, 也不会因为 glyph 自带留白而显得比别的图标小一圈。

形状刻意保持"粗": 符干 ≈ 图宽 9.0%, 符梁 ≈ 8.8%; 整枚音符再乘 [NOTE_SCALE]
(0.9) 后落笔, 16px 画布下符干仍有 ≈1.3px 实体像素(不是一条发丝线撑起来的)。
不使用任何细描边/符尾, 否则在状态栏、任务栏尺度会糊成灰点。

配色
    底: App 品牌绿 #16A34A(ui/lib/src/theme.dart 的 green 档), 同色系向下
        渐变到 #0C7A37 —— 只改明度不跨色相, 避免渐变在不同屏幕上偏青/偏黄。
    音符: 近白 #F8FAFC。
    图形是**留白 + 大圆角**的圆角方形(2026-12-02 用户口径「四角圆润一点, 不要占满」):
    图标本体只占画布的 [ICON_SCALE](86%), 四周留透明边; 圆角半径 [CORNER_R](30% 设计网格)
    ⇒ 视觉上是柔和的 squircle, 不是贴边的方片。

    Android legacy 产物是**不透明**图形: 圆角外 alpha=0, 圆角内 alpha 恒为 255
    (alpha 只出现 0/255 两级, 不做整图半透明、不做透明底 —— 未接入 adaptive icon
    时, 透明底会在部分 launcher 上露出黑底/棋盘格)。桌面产物(.ico / packaging PNG)
    的圆角边缘保留抗锯齿 alpha, 免得任务栏/标题栏上出现硬锯齿。

Android 自适应图标(API 26+)
    `mipmap-anydpi-v26/ic_launcher.xml` 引 `@drawable/ic_launcher_background`(品牌绿
    渐变) + `@mipmap/ic_launcher_foreground`(透明底音符 PNG, 5 档密度)。前景画在
    108dp 画布上、音符再缩到 ~90% 以落在 66dp 安全圆内(launcher 会任意裁形状, 超出
    安全区的部分会被切掉)。API<26 仍用 legacy `mipmap-*/ic_launcher.png`。

可复现性
    产物字节只由三样东西决定: 本脚本 + Pillow 版本 + 目标尺寸(编码层还受 zlib 版本
    影响, 换机器可能只差压缩策略)。PNG 不写时间戳等易变字段, .ico 逐尺寸独立走同
    一条「4x 超采样 → LANCZOS」路径。
    · `--check`        逐字节比对(本机口径, 进 `ci-gates verify`);
    · `--check-pixels` 只比尺寸 + 解码后的像素(CI 口径: runner 的 zlib/Pillow 与本地
      不完全一致时, 字节差异不代表图形漂移)。

用法
    python3 tools/gen-icon.py            # = --write: 生成并写全部产物
    python3 tools/gen-icon.py --check    # 只比对, 不写盘; 有差异退 1
    python3 tools/gen-icon.py --only ios,macos
    python3 tools/gen-icon.py --dry-run  # 只打印清单与哈希, 不写盘
    python3 tools/gen-icon.py --out /tmp/icons   # 试跑到别处, 不碰仓库产物
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import sys
from pathlib import Path

from PIL import Image, ImageDraw
from PIL import __version__ as PILLOW_VERSION

REPO_ROOT = Path(__file__).resolve().parent.parent
RES = REPO_ROOT / "ui/android/app/src/main/res"

# --- 配色(概念只在此处拼写一次) ---------------------------------------------
GREEN_TOP = (22, 163, 74)  # #16A34A  品牌绿(theme.dart green 档)
GREEN_BOTTOM = (12, 122, 55)  # #0C7A37 同色系深一档, 只做明度变化
NOTE = (248, 250, 252)  # #F8FAFC  近白
PNG_NOTICE = "Original geometric artwork by this project (CC0). No third-party asset."  # 给人类看, 不写进 PNG

SUPER = 4  # 超采样倍数: 4x 画布上作画, 再 LANCZOS 缩小 → 边缘干净无锯齿

# --- 形状常量(归一化到 0..1000 的设计网格, 与最终像素尺寸无关) --------------
# 网格取 1000 是为了让「48px 下符干至少 1.6px」这类约束能直接口算。
GRID = 1000.0
CORNER_R = 300.0  # 圆角半径 = 30% 设计网格(2026-12-02 用户口径「四角圆润一点」;
                  # 21% 时在小图标下仍读成方片)
ICON_SCALE = 0.86  # 图标本体占画布的比例, 剩下 14% 是四周透明留白(「不要占满」)。
                  # 与 CORNER_R 一起决定观感: 留白太小 = 还是方片, 太大 = 图标比邻居小一圈。
STEM_W = 90.0  # 符干宽度 ≈ 9.0%: 16px 画布上仍有 ~1.4px 实体
BEAM_T = 88.0  # 符梁厚度 ≈ 8.8%
HEAD_RX, HEAD_RY = 104.0, 90.0  # 符头椭圆: 横向压扁一点, 比正圆更像符头(RY 再小,
                                # 48px 下符头就只剩一个点, 读不出"两个符头")
HEAD_L = (330.0, 700.0)  # 左符头圆心
HEAD_R = (682.0, 652.0)  # 右符头圆心: 只比左符头高 4.8% 网格 —— 高差再大, 斜梁就会
                         # 在右符干顶部堆成一坨, 两根符干糊成一个 blob(实测过)
STEM_H = 430.0  # 符干长度: 符头心到符梁轴线
BEAM_DROP = 46.0  # 符梁左→右下坠量: 与符头高差同向才读得出"斜梁"
BEAM_PAD = 1.10  # 符梁在两根符干外侧各探出的余量(倍符干宽): 1.05 时符梁会"咬进"
                 # 两根符干之间的空隙, 把两干连成一片; 实测 1.10 起才留得住缝

# 白色音符相对画布再缩 10%(2026-12-02 用户口径「音符再小一点」): 上面那组几何常量是
# 音符的**基准形状**, 真正落笔前整体乘 NOTE_SCALE, 缩放基准 = 音符外接框中心(由
# _note_bbox() 从形状常量算出, 不手抄数字) —— 所以音符不会在画布里漂移, 只是变小。
# 底色圆角方块(ICON_SCALE / CORNER_R)与四周留白**不跟着变**: 缩小的是「音符 vs 画布」
# 的比例, 不是整个图标。所有平台共用 _draw_note, 一起生效。
NOTE_SCALE = 0.90

ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]
ANDROID_DENSITY = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}

# Xcode 的槽位按设备、点数和倍率定义; 多个槽位可引用同一张 PNG。
APPLE_SLOTS = {
    "ios": {
        "iphone": {20: (2, 3), 29: (1, 2, 3), 40: (2, 3), 60: (2, 3)},
        "ipad": {20: (1, 2), 29: (1, 2), 40: (1, 2), 76: (1, 2), 83.5: (2,)},
        "ios-marketing": {1024: (1,)},
    },
    "macos": {"mac": {pt: (1, 2) for pt in (16, 32, 128, 256, 512)}},
}

# --- Android 自适应图标(API 26+) -------------------------------------------
# legacy PNG 的「留白 + 大圆角」**不套用到自适应图标**: 自适应图标的外观形状归 launcher
# (它把 108dp 画布按自己的圆/方/水滴遮罩裁切, 只保证中间 66dp 安全圆可见), 给背景层加
# 留白会被遮罩整个裁掉, 在会显示更多画布的 launcher 上反而露馅。所以背景层仍是全幅品牌
# 绿渐变, 「圆角/留白」由 launcher 自己决定 —— 这也是 Android 的设计意图。
#
# 规范: 画布 108dp, 安全区 = 直径 66dp 的圆(72dp 见方的"关键区")。
# 音符本身只占设计网格的 ~56%×61%, 直接铺满 108dp 会顶到安全圆边缘,
# 所以前景层再乘 [FG_SCALE] 留出生图余量(三端 launcher 的裁形各不相同)。
ADAPTIVE_DPI = 108  # 自适应图标前景/背景的基准 dp
ANDROID_ADAPTIVE_DENSITY = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
# 0.78 是算出来的, 不是拍脑袋: 音符墨迹的外接框在 1000 网格里是 (226,224)-(786,790),
# 相对画布中心的最远角 r≈384; 安全圆半径 = 66/108×500 ≈ 306 ⇒ 缩放上限 306/384 ≈ 0.796。
# 取 0.78 留 2% 余量, 圆形/水滴裁形下音符的符梁端不会被切掉。
# NOTE_SCALE 之后音符墨迹只有基准的 90%(上限抬到 ≈0.885), 这里**故意不跟着放大**:
# 用户要的是「音符变小」, 把前景补回去等于在 Android 26+ 上撤销这次缩小。
FG_SCALE = 0.78

# 自适应图标的两个 XML 由脚本一起写/一起校验: 它们和 PNG 是同一份"图标事实",
# 手改 XML 而不改脚本同样应该被 `--check` 抓到。
BACKGROUND_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- 由 tools/gen-icon.py 生成, 不要手改。
     自适应图标的背景层: 品牌绿竖向渐变(与 legacy 图标同一对颜色)。 -->
<shape xmlns:android="http://schemas.android.com/apk/res/android"
    android:shape="rectangle">
    <gradient
        android:angle="270"
        android:endColor="#0C7A37"
        android:startColor="#16A34A"
        android:type="linear" />
</shape>
"""

ADAPTIVE_ICON_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- 由 tools/gen-icon.py 生成, 不要手改。
     API 26+ 用自适应图标(launcher 自己裁圆/方/水滴), API<26 回落到
     mipmap-*/ic_launcher.png 的 legacy 图标。 -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
"""


def _len(size: float, px: int) -> float:
    """设计网格长度 → 超采样画布上的像素长度(浮点, 交给超采样消化)。"""
    return size / GRID * px * SUPER


def _pt(p: tuple[float, float], px: int) -> tuple[float, float]:
    return p[0] / GRID * px * SUPER, p[1] / GRID * px * SUPER


def _rounded_rect_mask(px: int) -> Image.Image:
    """圆角方形遮罩(超采样画布, L 模式)。圆角内 255, 圆角外 0。"""
    mask = Image.new("L", (px * SUPER,) * 2, 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, px * SUPER - 1, px * SUPER - 1], radius=_len(CORNER_R, px), fill=255
    )
    return mask


def _gradient(px: int) -> Image.Image:
    """品牌绿 → 深绿 的竖直渐变(先 1×256 采样再放大, 不产生色带)。"""
    ramp = Image.new("RGB", (1, 256))
    for y in range(256):
        t = y / 255.0
        ramp.putpixel(
            (0, y),
            tuple(round(GREEN_TOP[c] + (GREEN_BOTTOM[c] - GREEN_TOP[c]) * t) for c in range(3)),
        )
    return ramp.resize((px * SUPER, px * SUPER), Image.BILINEAR)


def _stem_tops() -> tuple[tuple[float, float], tuple[float, float]]:
    """两根符干的顶端(设计网格坐标): 符梁轴线所在的高度。"""
    return (HEAD_L[0], HEAD_L[1] - STEM_H), (HEAD_R[0], HEAD_R[1] - STEM_H)


def _beam_quad() -> list[tuple[float, float]]:
    """符梁四边形的四个角(设计网格坐标, 未缩放)。

    两端各越过符干外沿(见 BEAM_PAD)盖住符干顶, 但中间的空隙保持开放 ——
    缝一堵就变成"一个粗条 + 两个圆"而不是音符。
    """
    stem_top_l, stem_top_r = _stem_tops()
    pad = STEM_W * BEAM_PAD
    return [
        (stem_top_l[0] - pad, stem_top_l[1] - BEAM_T * 0.5),
        (stem_top_r[0] + pad, stem_top_r[1] - BEAM_T * 0.5 + BEAM_DROP),
        (stem_top_r[0] + pad, stem_top_r[1] + BEAM_T * 0.5 + BEAM_DROP),
        (stem_top_l[0] - pad, stem_top_l[1] + BEAM_T * 0.5),
    ]


def _note_bbox() -> tuple[float, float, float, float]:
    """音符墨迹的外接框 (x0, y0, x1, y1), 设计网格坐标。

    由形状常量算出(符头椭圆 + 符梁四边形 + 符干线宽), 不手抄数字: 以后调 HEAD_*/BEAM_*
    时 NOTE_SCALE 的缩放中心自动跟着走。
    """
    xs: list[float] = []
    ys: list[float] = []
    for head in (HEAD_L, HEAD_R):
        xs += [head[0] - HEAD_RX, head[0] + HEAD_RX]
        ys += [head[1] - HEAD_RY, head[1] + HEAD_RY]
    for x, y in _beam_quad():
        xs.append(x)
        ys.append(y)
    half = STEM_W * 0.5  # 符干线宽在轴两侧各占一半(PIL 的 line 不外扩线帽)
    for x, _ in _stem_tops():
        xs += [x - half, x + half]
    return min(xs), min(ys), max(xs), max(ys)


def _note_center() -> tuple[float, float]:
    """NOTE_SCALE 的缩放中心 = 音符外接框中心。"""
    x0, y0, x1, y1 = _note_bbox()
    return (x0 + x1) / 2.0, (y0 + y1) / 2.0


NOTE_CENTER = _note_center()


def _shrink(p: tuple[float, float]) -> tuple[float, float]:
    """基准形状坐标 → 实际落笔坐标: 绕音符外接框中心乘 [NOTE_SCALE]。"""
    return (
        NOTE_CENTER[0] + (p[0] - NOTE_CENTER[0]) * NOTE_SCALE,
        NOTE_CENTER[1] + (p[1] - NOTE_CENTER[1]) * NOTE_SCALE,
    )


def _draw_note(d: ImageDraw.ImageDraw, px: int) -> None:
    """八分音符: 双符头 + 双符干 + 斜符梁。

    顺序很重要: 先符干 → 再符梁 → 最后符头。符头压在符干底端上,
    交接处不会出现台阶或缝隙。

    所有几何先过 [_shrink] 等比缩小(线宽也乘), 再换算成像素 —— 所以"音符小 10%"
    就是一条常量, 不会出现笔画粗细与形状脱节的漂移。
    """
    stem_top_l, stem_top_r = _stem_tops()
    stem_w = max(1, int(round(_len(STEM_W * NOTE_SCALE, px))))

    for top, head in ((stem_top_l, HEAD_L), (stem_top_r, HEAD_R)):
        d.line(
            [_pt(_shrink(top), px), _pt(_shrink((head[0], head[1] - HEAD_RY * 0.4)), px)],
            fill=NOTE,
            width=stem_w,
        )

    # 符梁: 一个四边形(不是两条线), 上下沿平行下坠 ⇒ 厚度恒定,
    # 小尺寸下不会一头粗一头细。
    d.polygon([_pt(_shrink(p), px) for p in _beam_quad()], fill=NOTE)

    for head in (HEAD_L, HEAD_R):
        d.ellipse(
            [
                _pt(_shrink((head[0] - HEAD_RX, head[1] - HEAD_RY)), px),
                _pt(_shrink((head[0] + HEAD_RX, head[1] + HEAD_RY)), px),
            ],
            fill=NOTE,
        )


def render_square(px: int) -> Image.Image:
    """满幅 RGB 图形: iOS 直接使用, 其他平台继续加圆角与留白。"""
    art = _gradient(px)
    _draw_note(ImageDraw.Draw(art), px)
    return art.resize((px, px), Image.LANCZOS)


def render(px: int, *, opaque_corner: bool) -> Image.Image:
    """画一个 px×px 的图标。

    opaque_corner=True  → Android 口径: alpha 只有 0/255(圆角外透明, 圆角内不透明)。
    opaque_corner=False → 桌面口径: 圆角边缘保留抗锯齿 alpha(任务栏 / .ico 需要)。
    """
    # 音符直接画在品牌绿渐变底上。早期一版是「音符画在黑底 → 按圆角遮罩 paste」,
    # 结果遮罩外沿把黑色混进了整张图, 产物看上去是黑板而不是品牌绿。
    #
    # 做法同 render_foreground: 在 ICON_SCALE 的内层画布上按同一套几何作画, 再居中
    # 贴到透明大画布 —— 不缩放整张位图, 所以小尺寸下的笔画粗细仍由 STEM_W 等常量
    # 直接决定(不会出现「留白版线条更细」的漂移)。
    inner = max(8, int(round(px * ICON_SCALE)))
    body = render_square(inner).convert("RGBA")
    mask = _rounded_rect_mask(inner).resize((inner, inner), Image.LANCZOS)
    if opaque_corner:
        mask = mask.point(lambda a: 255 if a >= 128 else 0)
    body.putalpha(mask)

    out = Image.new("RGBA", (px, px), (0, 0, 0, 0))
    off = (px - inner) // 2
    out.alpha_composite(body, (off, off))
    return out


def render_foreground(px: int) -> Image.Image:
    """自适应图标的前景层: 透明底 + 音符, 音符再缩 [FG_SCALE] 落在安全圆内。

    做法是「在缩小后的内层画布上按同一套几何画, 再居中贴到大画布」——不缩放整张
    位图, 所以小尺寸下的笔画粗细仍然由 [STEM_W] 等常量直接决定(与 legacy 图标
    同一套形状, 不会出现"自适应版线条更细"的漂移)。
    """
    inner = max(8, int(round(px * FG_SCALE)))
    layer = Image.new("RGBA", (inner * SUPER, inner * SUPER), (0, 0, 0, 0))
    _draw_note(ImageDraw.Draw(layer), inner)
    note = layer.resize((inner, inner), Image.LANCZOS)
    out = Image.new("RGBA", (px, px), (0, 0, 0, 0))
    off = (px - inner) // 2
    out.alpha_composite(note, (off, off))
    return out


def _png_bytes(img: Image.Image) -> bytes:
    """PNG: optimize 压缩。产物只含 IHDR/IDAT/IEND —— Pillow 不写 tIME/文本块,
    所以没有时间戳这类易变字段, 字节可复现。图形来源写在文件头与本脚本文档里,
    不靠 PNG 元数据承载(Pillow 的 save(png, software=/notice=) 参数会被静默丢弃,
    实测过, 所以不传)。"""
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def _ico_bytes(sizes: list[int]) -> bytes:
    """多尺寸 .ico: 每个尺寸独立渲染(4x 超采样 + LANCZOS)后一起打包。

    注意 Pillow 的 ICO writer: 它以**根图**的边长为上限, `size > min(base.size)`
    的条目会被静默丢掉(实测: 根图给 16px 时, 7 个尺寸只剩 1 个, 产物 657 B)。
    所以根图必须是最大的那张(256), 其余走 append_images。
    """
    images = {n: render(n, opaque_corner=False) for n in sizes}
    largest = max(sizes)
    base = images[largest]
    rest = [images[n] for n in sizes if n != largest]
    buf = io.BytesIO()
    base.save(buf, format="ICO", sizes=[(n, n) for n in sizes], append_images=rest)
    data = buf.getvalue()

    # 自校验: 宁可写盘前报错, 也不要交一个只剩一个尺寸的 .ico
    probe = Image.open(io.BytesIO(data))
    got = {s for s in probe.info.get("sizes", ())}
    missing = {(n, n) for n in sizes} - got
    if missing:
        raise RuntimeError(f".ico 缺尺寸 {sorted(missing)}(Pillow ICO writer 行为变了?)")
    return data


def _apple_targets(platform: str) -> list[dict]:
    """从必需槽位生成清单, 不依赖磁盘上可能缺项的 Contents.json。"""
    root = REPO_ROOT / "ui" / platform / "Runner/Assets.xcassets/AppIcon.appiconset"
    images = []
    files = {}
    for idiom, sizes in APPLE_SLOTS[platform].items():
        for pt, scales in sizes.items():
            size = f"{pt}x{pt}"
            for scale in scales:
                px = int(pt * scale)  # iPad Pro: 83.5pt @2x = 167px
                name = (f"Icon-App-{size}@{scale}x.png" if platform == "ios"
                        else f"app_icon_{px}.png")
                images.append({"size": size, "idiom": idiom, "filename": name, "scale": f"{scale}x"})
                files[name] = px
    catalog = {"images": images, "info": {"version": 1, "author": "xcode"}}
    text = json.dumps(catalog, indent=2, separators=(",", " : ")) + "\n"
    out = [{"path": root / "Contents.json", "kind": platform, "px": None, "text": text}]
    out.extend({"path": root / name, "kind": platform, "px": px} for name, px in files.items())
    return out


def targets() -> list[dict]:
    """产物清单: path / kind / px(ICO 与文本为 None)。"""
    out = [{"path": RES / f"mipmap-{d}" / "ic_launcher.png", "kind": "android", "px": px} for d, px in ANDROID_DENSITY.items()]
    out.append({"path": REPO_ROOT / "packaging/linux/minincm.png", "kind": "desktop", "px": 256})
    out.append({"path": REPO_ROOT / "packaging/windows/minincm.png", "kind": "desktop", "px": 256})
    out.append({"path": REPO_ROOT / "ui/windows/runner/resources/app_icon.ico", "kind": "ico", "px": None})
    out += [
        {"path": RES / f"mipmap-{d}" / "ic_launcher_foreground.png", "kind": "android_fg", "px": px}
        for d, px in ANDROID_ADAPTIVE_DENSITY.items()
    ]
    out.append({"path": RES / "mipmap-anydpi-v26" / "ic_launcher.xml", "kind": "xml", "px": None,
                "text": ADAPTIVE_ICON_XML})
    out.append({"path": RES / "drawable" / "ic_launcher_background.xml", "kind": "xml", "px": None,
                "text": BACKGROUND_XML})
    for platform in APPLE_SLOTS:
        out.extend(_apple_targets(platform))
    return out


GROUPS = ("android", "linux", "windows", *APPLE_SLOTS)
GROUP_OF = {"android": "android", "android_fg": "android", "xml": "android",
            "desktop": "linux", "ico": "windows", **{p: p for p in APPLE_SLOTS}}


def _same_pixels(a: bytes, b: bytes) -> bool:
    """两份产物文件是否"图形相同": 尺寸一致 + 解码后像素逐点一致。

    只覆盖 PNG/ICO; XML 和 JSON 走字节比对。
    """
    try:
        ia = Image.open(io.BytesIO(a))
        ib = Image.open(io.BytesIO(b))
    except Exception:
        return False
    if ia.size != ib.size:
        return False
    if (ia.format or "") != (ib.format or ""):
        return False
    # iOS 期望 RGB: 即使 alpha 全为 255 或 tRNS 指向未用颜色, 也不能放行。
    if ib.mode == "RGB" and (ia.mode != "RGB" or "transparency" in ia.info):
        return False
    if ia.format == "ICO":
        sa = {s for s in ia.info.get("sizes", ())}
        sb = {s for s in ib.info.get("sizes", ())}
        if sa != sb:
            return False
        for size in sorted(sa):
            ia.size = ib.size = size
            if ia.convert("RGBA").tobytes() != ib.convert("RGBA").tobytes():
                return False
        return True
    return ia.convert("RGBA").tobytes() == ib.convert("RGBA").tobytes()


def _atoms(t: dict) -> list[tuple[Path, bytes]]:
    """一个 target 展开成 (路径, 字节); --check 与 --write 共用同一条生成路径。"""
    if t["kind"] == "ico":
        return [(t["path"], _ico_bytes(ICO_SIZES))]
    if "text" in t:
        return [(t["path"], t["text"].encode("utf-8"))]
    if t["kind"] == "ios":
        return [(t["path"], _png_bytes(render_square(t["px"])))]
    if t["kind"] == "android_fg":
        return [(t["path"], _png_bytes(render_foreground(t["px"])))]
    return [(t["path"], _png_bytes(render(t["px"], opaque_corner=t["kind"] == "android")))]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="生成五端应用图标(原创几何音乐标)。")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--write", action="store_true", help="生成并写全部产物(默认)")
    mode.add_argument("--check", action="store_true", help="内存重生成后与磁盘逐字节比对, 不一致退 1")
    mode.add_argument(
        "--check-pixels",
        action="store_true",
        help="CI 口径: 只比尺寸与解码后的像素(编码层 zlib 差异不算漂移), 不一致退 1",
    )
    ap.add_argument("--only", default=",".join(GROUPS), help=f"逗号分隔子集(默认全部): {','.join(GROUPS)}")
    ap.add_argument("--out", default=None, help="在该目录下的同构路径生成或校验, 不碰仓库产物")
    ap.add_argument("--dry-run", action="store_true", help="只打印清单与哈希, 不写盘")
    args = ap.parse_args(argv)

    groups = {g.strip() for g in args.only.split(",") if g.strip()}
    unknown = groups - set(GROUPS)
    if unknown:
        ap.error(f"--only 未知分组: {', '.join(sorted(unknown))}(可用: {','.join(GROUPS)})")

    ts = [t for t in targets() if GROUP_OF[t["kind"]] in groups]
    out_root = Path(args.out).expanduser() if args.out else None
    checking, dry = (args.check or args.check_pixels), args.dry_run
    pixel_mode = args.check_pixels

    bad = 0
    for t in ts:
        for path, data in _atoms(t):
            rel = path.relative_to(REPO_ROOT)
            dest = out_root / rel if out_root else path
            shown = str(dest if out_root else rel)
            digest = hashlib.sha256(data).hexdigest()[:12]
            if dry:
                print(f"[dry-run] {shown}  {len(data):>7} B  sha256:{digest}")
                continue
            if checking:
                if not dest.is_file():
                    print(f"MISSING  {shown}")
                    bad += 1
                    continue
                actual = dest.read_bytes()
                if actual == data:
                    print(f"OK       {shown}  {len(data):>7} B  sha256:{digest}")
                elif pixel_mode and "text" not in t and _same_pixels(actual, data):
                    print(f"OK*      {shown}  像素一致/字节不同(编码器差异)  {len(data):>7} B")
                else:
                    print(f"DIFF     {shown}  磁盘 {len(actual)} B / 期望 {len(data)} B")
                    bad += 1
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
            print(f"WROTE    {shown}  {len(data):>7} B  sha256:{digest}")

    if checking:
        if bad:
            print(f"\n--check 失败: {bad} 个产物与源码不一致 → 跑 `python3 tools/gen-icon.py --write` 后一并提交。")
            return 1
        print(f"\n--check 通过: {len(ts)} 个产物与源码一致(Pillow {PILLOW_VERSION})。")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
