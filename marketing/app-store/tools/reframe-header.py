#!/usr/bin/env python3
"""Re-lay out the product page header so it survives the iPhone crop.

The App Store shows the whole 3840x1646 header on iPad and Mac, but on iPhone
it shows only the middle ~2720 px (x ~560..3280) and puts the back button
(top left) and the mute/share pill (top right, x ~2530..3150, y ~380..650)
over it. Apple's own art safe area is 1646x661 at (1097, 493).

The 1.2.09 header had the headline from x 454 and the phone to x 3330 with its
top at y 212, so on iPhone the headline lost its first letters and the pill
sat on the phone. This script lifts the two layers out of every frame of the
existing header (frame minus the page's clean background plate), scales them
down and puts them back inside the iPhone-visible area:

  headline  x 980..~2085, y 680..~1156 (clear of the back button)
  phone     x 2300..~2997, top at y 700 (below the top-right pill)

Background plates are the empty frames between pages; during a page change
the background is a crossfade of two plates, solved per frame from the
left-edge strip, which never holds content.

The input is the ORIGINAL 1.2.09 header (the frame numbers and positions
above are measured on it), not the reframed one now in its place:
  git show b067e7f:marketing/app-store/1.2.09/header/MAD-header-3840x1646.mp4 > orig.mp4

Usage:
  python3 reframe-header.py orig.mp4 out.mp4             # video, audio copied
  ffmpeg -i out.mp4 -vf "select=eq(n\\,60)" -frames:v 1 -pix_fmt rgb24 out.png
The still is frame 60 of the new video (page 1 at rest), so it matches it.
Needs numpy, Pillow and ffmpeg.
"""

import subprocess
import sys
from multiprocessing import Pool

import numpy as np
from PIL import Image

W, H = 3840, 1646

# Clean background frame per page, in page order (streak, unlock, flyover,
# friends, closet). The loop is seamless: closet crossfades back into streak.
PLATE_FRAMES = [825, 160, 325, 492, 660]
# Frame ranges in which page i's background crossfades into page i+1's.
FADES = [
    (130, 160, 0, 1),
    (295, 330, 1, 2),
    (460, 497, 2, 3),
    (625, 662, 3, 4),
    (790, 829, 4, 0),
]
PAGE_SPANS = [
    (0, 130, 0),
    (160, 295, 1),
    (330, 460, 2),
    (497, 625, 3),
    (662, 790, 4),
    (829, 10**9, 0),
]

# Source layer bands and the new placement.
TEXT_BAND = (380, 2150)  # x range holding label, headline, line
TEXT_SRC = (454, 490)  # top-left of the text block in the source
TEXT_DST = (980, 680)
TEXT_SCALE = 0.76

PHONE_BAND = (2100, 3640)  # phone body plus its shadow
BODY_BAND = (2340, 3370)  # where the phone body itself can be
SHADOW = 60  # shadow margin moved with the body
CLEAR = 110  # margin around the old body replaced by clean background
FEATHER = 80
PHONE_SRC = (2380, 212)  # phone body's left edge and resting top
PHONE_DST = (2300, 700)
PHONE_SCALE = 0.74


def read_frames(path, select=None):
    vf = ["-vf", f"select=eq(n\\,{select})"] if select is not None else []
    p = subprocess.Popen(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            path,
            *vf,
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-",
        ],
        stdout=subprocess.PIPE,
    )
    n = W * H * 3
    while True:
        b = p.stdout.read(n)
        if len(b) < n:
            break
        yield np.frombuffer(b, np.uint8).reshape(H, W, 3)
    p.wait()


def load_plates(path):
    want = set(PLATE_FRAMES)
    got = {}
    for i, f in enumerate(read_frames(path)):
        if i in want:
            got[i] = f.astype(np.float32)
        if len(got) == len(want):
            break
    return [got[i] for i in PLATE_FRAMES]


def background(i, f, plates):
    for a, b, pa, pb in FADES:
        if a <= i <= b:
            A, B = plates[pa], plates[pb]
            # Solve f ~= A + t(B - A) on the content-free left strip.
            fa = f[:, :300] - A[:, :300]
            ba = B[:, :300] - A[:, :300]
            den = float((ba * ba).sum())
            t = float((fa * ba).sum()) / den if den else 0.0
            t = min(max(t, 0.0), 1.0)
            return A + (B - A) * t
    for a, b, p in PAGE_SPANS:
        if a <= i < b:
            return plates[p]
    return plates[0]


def resize_premult(rgb, alpha, scale):
    """Scale an RGB layer with alpha without dark fringes."""
    h, w = alpha.shape
    size = (max(1, round(w * scale)), max(1, round(h * scale)))
    pm = np.dstack([rgb * alpha[..., None], alpha])
    chans = [
        np.asarray(Image.fromarray(pm[..., c]).resize(size, Image.LANCZOS))
        for c in range(4)
    ]
    out = np.dstack(chans)
    a = np.clip(out[..., 3], 0, 1)
    col = np.where(
        a[..., None] > 1e-4, out[..., :3] / np.maximum(a, 1e-4)[..., None], 0
    )
    return np.clip(col, 0, 255), a


def paste(dst, rgb, alpha, x, y):
    h, w = alpha.shape
    x0, y0 = max(x, 0), max(y, 0)
    x1, y1 = min(x + w, W), min(y + h, H)
    if x1 <= x0 or y1 <= y0:
        return
    sa = alpha[y0 - y : y1 - y, x0 - x : x1 - x, None]
    sc = rgb[y0 - y : y1 - y, x0 - x : x1 - x]
    dst[y0:y1, x0:x1] = dst[y0:y1, x0:x1] * (1 - sa) + sc * sa


PLATES = None


def _init(plates):
    global PLATES
    PLATES = plates


def render(args):
    i, frame = args
    plates = PLATES
    f = frame.astype(np.float32)
    bg = background(i, f, plates)
    # Start from the real frame so the drifting background flame and ripple
    # stay live; only where the old text and phone were is the estimated
    # background put back.
    out = f.copy()

    # Text: white over the background, so un-blend it against white.
    tx0, tx1 = TEXT_BAND
    fb, bb = f[:, tx0:tx1], bg[:, tx0:tx1]
    raw = np.clip(((fb - bb) / np.maximum(255 - bb, 1)).max(2), 0, 1)
    # The backgrounds carry a faint animated ripple; drop that floor so it
    # doesn't come along as a haze around the moved text.
    ta = np.clip((raw - 0.05) / 0.95, 0, 1)
    # The text strip holds nothing but text and background: always show the
    # clean background there, feathered into the live frame at its sides.
    ramp = np.ones(tx1 - tx0, np.float32)
    ramp[:FEATHER] = np.linspace(0, 1, FEATHER)
    ramp[-FEATHER:] = np.linspace(1, 0, FEATHER)
    rt = ramp[None, :, None]
    out[:, tx0:tx1] = fb * (1 - rt) + bb * rt

    # Phone: the body is filled per row between its outermost clearly
    # different pixels (so screen pixels close to the background colour don't
    # leave holes). Its shadow is the darkening within SHADOW px of the body;
    # only darkening, so the lighter drifting background flame stays put.
    px0, px1 = PHONE_BAND
    fp, bp = f[:, px0:px1], bg[:, px0:px1]
    d = np.abs(fp - bp).max(2)
    bw = d.shape[1]
    cols = np.arange(bw)
    strong = (d > 18) & (cols >= BODY_BAND[0] - px0) & (cols < BODY_BAND[1] - px0)
    rows = strong.any(1)
    pa = np.zeros_like(d)
    if rows.any():
        left = np.where(rows, np.argmax(strong, 1), bw)
        right = np.where(rows, bw - 1 - np.argmax(strong[:, ::-1], 1), -1)
        hull = (cols >= left[:, None]) & (cols <= right[:, None])
        win = np.lib.stride_tricks.sliding_window_view

        def grow(r):
            lp = np.pad(left, r, constant_values=bw)
            rp = np.pad(right, r, constant_values=-1)
            gl = win(lp, 2 * r + 1).min(1) - r
            gr = win(rp, 2 * r + 1).max(1) + r
            return (cols >= gl[:, None]) & (cols <= gr[:, None])

        darker = (bp - fp).mean(2)
        soft = np.clip((darker - 12) / 28, 0, 1) * grow(SHADOW)
        pa = np.maximum(soft, hull.astype(np.float32))
        pa[pa < 0.03] = 0
        # Put the clean background back over the old phone and all of its
        # glow, feathered so the edge of the patch doesn't show.
        steps = range(CLEAR, CLEAR + FEATHER + 1, FEATHER // 4)
        rp_ = (sum(grow(r).astype(np.float32) for r in steps) / len(steps))[..., None]
        out[:, px0:px1] = fp * (1 - rp_) + bp * rp_

    if ta.any():
        rgb, a = resize_premult(np.full(fb.shape, 255, np.float32), ta, TEXT_SCALE)
        paste(
            out,
            rgb,
            a,
            round(TEXT_DST[0] + (tx0 - TEXT_SRC[0]) * TEXT_SCALE),
            round(TEXT_DST[1] - TEXT_SRC[1] * TEXT_SCALE),
        )
    if pa.any():
        rgb, a = resize_premult(fp, pa, PHONE_SCALE)
        paste(
            out,
            rgb,
            a,
            round(PHONE_DST[0] + (px0 - PHONE_SRC[0]) * PHONE_SCALE),
            round(PHONE_DST[1] - PHONE_SRC[1] * PHONE_SCALE),
        )

    return np.clip(out + 0.5, 0, 255).astype(np.uint8).tobytes()


def main():
    src, dst = sys.argv[1], sys.argv[2]
    plates = load_plates(src)
    if "--still" in sys.argv:
        n = int(sys.argv[sys.argv.index("--still") + 1])
        frame = next(read_frames(src, select=n))
        _init(plates)
        buf = render((n, frame))
        Image.frombytes("RGB", (W, H), buf).save(dst)
        return

    enc = subprocess.Popen(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            f"{W}x{H}",
            "-r",
            "30",
            "-i",
            "-",
            "-i",
            src,
            "-map",
            "0:v",
            "-map",
            "1:a",
            "-c:a",
            "copy",
            "-c:v",
            "libx264",
            "-preset",
            "slow",
            "-crf",
            "16",
            "-pix_fmt",
            "yuv420p",
            "-profile:v",
            "high",
            "-movflags",
            "+faststart",
            "-shortest",
            dst,
        ],
        stdin=subprocess.PIPE,
    )
    jobs = enumerate(read_frames(src))
    with Pool(4, initializer=_init, initargs=(plates,)) as pool:
        for k, buf in enumerate(pool.imap(render, jobs, chunksize=2)):
            enc.stdin.write(buf)
            if k % 60 == 0:
                print(f"frame {k}", file=sys.stderr, flush=True)
    enc.stdin.close()
    enc.wait()


if __name__ == "__main__":
    main()
