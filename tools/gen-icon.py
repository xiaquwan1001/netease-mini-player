#!/usr/bin/env python3
"""生成三端应用图标(Android mipmap / Windows .ico / Linux+Windows 打包 PNG)。

为什么不用 Flutter 默认 logo
    ui/ 里从未跑过 flutter_launcher_icons(全仓无该依赖、无 pubspec 配置),
    所以 res/mipmap-*/ic_launcher.png、ui/windows/runner/resources/app_icon.ico、
    packaging/{linux,windows}/minincm.png 一直是 `flutter create` 的默认蓝色
    无人机标。本脚本一次性把 7 处产物换成项目自己的音乐标。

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

形状刻意保持"粗": 符干 ≈ 图宽 9.0%, 符梁 ≈ 8.8% ⇒ 最小画布 16px 下符干仍有
实体像素(不是一条发丝线撑起来的)。不使用任何细描边/符尾, 否则在状态栏、
任务栏尺度会糊成灰点。

配色
    底: App 品牌绿 #16A34A(ui/lib/src/theme.dart 的 green 档), 同色系向下
        渐变到 #0C7A37 —— 只改明度不跨色相, 避免渐变在不同屏幕上偏青/偏黄。
    音符: 近白 #F8FAFC。
    Android 产物是**不透明**圆角方形: 圆角外 alpha=0, 圆角内 alpha 恒为 255
    (alpha 只出现 0/255 两级, 不做整图半透明、不做透明底 —— 未接入 adaptive icon
    时, 透明底会在部分 launcher 上露出黑底/棋盘格)。

可复现性
    产物字节只由三样东西决定: 本脚本 + Pillow 版本 + 目标尺寸。PNG 不写时间戳
    等易变字段, .ico 逐尺寸独立走同一条「4x 超采样 → LANCZOS」路径。
    `--check` 在内存里重画一遍再与磁盘逐字节比对, 不一致退 1(可直接进 CI 门)。

用法
    python3 tools/gen-icon.py            # = --write: 生成并写全部产物
    python3 tools/gen-icon.py --check    # 只比对, 不写盘; 有差异退 1
    python3 tools/gen-icon.py --only android,linux
    python3 tools/gen-icon.py --dry-run  # 只打印清单与哈希, 不写盘
    python3 tools/gen-icon.py --out /tmp/icons   # 试跑到别处, 不碰仓库产物
"""

from __future__ import annotations

import argparse
import hashlib
import io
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
CORNER_R = 210.0  # 圆角半径 = 21% 边长(Android 自适应图标安全区口径, 视觉接近 squircle)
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

ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]
ANDROID_DENSITY = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}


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


def _draw_note(d: ImageDraw.ImageDraw, px: int) -> None:
    """八分音符: 双符头 + 双符干 + 斜符梁。

    顺序很重要: 先符干 → 再符梁 → 最后符头。符头压在符干底端上,
    交接处不会出现台阶或缝隙。
    """
    stem_top_l = (HEAD_L[0], HEAD_L[1] - STEM_H)
    stem_top_r = (HEAD_R[0], HEAD_R[1] - STEM_H)
    stem_w = max(1, int(round(_len(STEM_W, px))))

    for top, head in ((stem_top_l, HEAD_L), (stem_top_r, HEAD_R)):
        d.line(
            [_pt(top, px), _pt((head[0], head[1] - HEAD_RY * 0.4), px)],
            fill=NOTE,
            width=stem_w,
        )

    # 符梁: 一个四边形(不是两条线), 上下沿平行下坠 ⇒ 厚度恒定,
    # 小尺寸下不会一头粗一头细。两端各越过符干外沿(见 BEAM_PAD)盖住符干顶,
    # 但中间的空隙保持开放 —— 缝一堵就变成"一个粗条 + 两个圆"而不是音符。
    pad = STEM_W * BEAM_PAD
    beam = [
        (stem_top_l[0] - pad, stem_top_l[1] - BEAM_T * 0.5),
        (stem_top_r[0] + pad, stem_top_r[1] - BEAM_T * 0.5 + BEAM_DROP),
        (stem_top_r[0] + pad, stem_top_r[1] + BEAM_T * 0.5 + BEAM_DROP),
        (stem_top_l[0] - pad, stem_top_l[1] + BEAM_T * 0.5),
    ]
    d.polygon([_pt(p, px) for p in beam], fill=NOTE)

    for head in (HEAD_L, HEAD_R):
        d.ellipse(
            [_pt((head[0] - HEAD_RX, head[1] - HEAD_RY), px), _pt((head[0] + HEAD_RX, head[1] + HEAD_RY), px)],
            fill=NOTE,
        )


def render(px: int, *, opaque_corner: bool) -> Image.Image:
    """画一个 px×px 的图标。

    opaque_corner=True  → Android 口径: alpha 只有 0/255(圆角外透明, 圆角内不透明)。
    opaque_corner=False → 桌面口径: 圆角边缘保留抗锯齿 alpha(任务栏 / .ico 需要)。
    """
    # 音符直接画在品牌绿渐变底上。早期一版是「音符画在黑底 → 按圆角遮罩 paste」,
    # 结果遮罩外沿把黑色混进了整张图, 产物看上去是黑板而不是品牌绿。
    art = _gradient(px)
    _draw_note(ImageDraw.Draw(art), px)

    out = art.resize((px, px), Image.LANCZOS).convert("RGBA")
    if opaque_corner:
        hard = _rounded_rect_mask(px).resize((px, px), Image.LANCZOS).point(lambda a: 255 if a >= 128 else 0)
        out.putalpha(hard)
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


def targets() -> list[dict]:
    """产物清单: path / kind(android|desktop|ico) / px(ico 为 None, 见 ICO_SIZES)。"""
    out = [{"path": RES / f"mipmap-{d}" / "ic_launcher.png", "kind": "android", "px": px} for d, px in ANDROID_DENSITY.items()]
    out.append({"path": REPO_ROOT / "packaging/linux/minincm.png", "kind": "desktop", "px": 256})
    out.append({"path": REPO_ROOT / "packaging/windows/minincm.png", "kind": "desktop", "px": 256})
    out.append({"path": REPO_ROOT / "ui/windows/runner/resources/app_icon.ico", "kind": "ico", "px": None})
    return out


GROUPS = ("android", "linux", "windows")
GROUP_OF = {"android": "android", "desktop": "linux", "ico": "windows"}


def _atoms(t: dict) -> list[tuple[Path, bytes]]:
    """一个 target 展开成 (路径, 字节); --check 与 --write 共用同一条生成路径。"""
    if t["kind"] == "ico":
        return [(t["path"], _ico_bytes(ICO_SIZES))]
    return [(t["path"], _png_bytes(render(t["px"], opaque_corner=t["kind"] == "android")))]


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description="生成三端应用图标(原创几何音乐标)。")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--write", action="store_true", help="生成并写全部产物(默认)")
    mode.add_argument("--check", action="store_true", help="内存重生成后与磁盘逐字节比对, 不一致退 1")
    ap.add_argument("--only", default=",".join(GROUPS), help=f"逗号分隔子集(默认全部): {','.join(GROUPS)}")
    ap.add_argument("--out", default=None, help="改写到该目录下的同构路径, 不碰仓库产物")
    ap.add_argument("--dry-run", action="store_true", help="只打印清单与哈希, 不写盘")
    args = ap.parse_args(argv)

    groups = {g.strip() for g in args.only.split(",") if g.strip()}
    unknown = groups - set(GROUPS)
    if unknown:
        ap.error(f"--only 未知分组: {', '.join(sorted(unknown))}(可用: {','.join(GROUPS)})")

    ts = [t for t in targets() if GROUP_OF[t["kind"]] in groups]
    out_root = Path(args.out).expanduser() if args.out else None
    checking, dry = args.check, args.dry_run

    bad = 0
    for t in ts:
        for path, data in _atoms(t):
            rel = path.relative_to(REPO_ROOT)
            shown = str(out_root / rel) if out_root else str(rel)
            digest = hashlib.sha256(data).hexdigest()[:12]
            if dry:
                print(f"[dry-run] {shown}  {len(data):>7} B  sha256:{digest}")
                continue
            if checking:
                if not path.exists():
                    print(f"MISSING  {shown}")
                elif path.read_bytes() == data:
                    print(f"OK       {shown}  {len(data):>7} B  sha256:{digest}")
                else:
                    print(f"DIFF     {shown}  磁盘 {path.stat().st_size} B / 期望 {len(data)} B")
                    bad += 1
                continue
            dest = out_root / rel if out_root else path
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
