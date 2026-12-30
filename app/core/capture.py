"""Camera information, assisted focusing, offline Motion Photo playback and assembly."""
from __future__ import annotations

import os
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image
from PySide6.QtGui import QImage

from app.core.photo_analysis import load_preview
from app.core.engine import get_engine

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
_LOCAL=Path(__file__).resolve().parents[2]/"tools/_out/exiftool/package/bin/exiftool.exe"
TOOL=shutil.which("exiftool") or (str(_LOCAL) if _LOCAL.is_file() else None)


def exiftool(paths):
    tool = TOOL
    if not tool or not paths:
        return {}
    names = """Make Model ImageWidth ImageHeight Orientation SerialNumber LensModel FocalLength
        ISO FNumber ExposureTime ExposureCompensation WhiteBalance Flash MeteringMode ExposureMode
        DateTimeOriginal SubSecTimeOriginal AFImageWidth AFImageHeight AFAreaXPosition
        AFAreaYPosition AFAreaWidth AFAreaHeight AFAreaXPositions AFAreaYPositions
        AFAreaWidths AFAreaHeights FocusPixel FocusLocation AFPointPosition
        AFFrameSize AFAreas AFAreaSize AFAreaXPosition1 AFAreaYPosition1 PrimaryAFPoint
        AFPointSelected AFPointCoordinates AFSelectedArea
        PictureControlName FilmMode FilmSimulation BurstUUID BurstID PixelShiftGroupID
        BracketSequence SequenceNumber HDRPQ FocusFrameSize AFFocusArea
        BracketMode BracketValue PixelShiftInfo PixelShiftShots PixelShiftShotNumber
        Software Artist Copyright FocalLengthIn35mmFormat PictureStyle
        PictureControlVersion PictureControlBase Sharpness Contrast Brightness Saturation HueAdjustment""".split()
    # -n on AFPointsInFocus would return Canon bit masks instead of point indices.
    formatted = {"PictureControlName", "FilmMode", "FilmSimulation", "PictureStyle",
                 "WhiteBalance", "Flash", "MeteringMode", "ExposureMode", "FocalLengthIn35mmFormat"}
    command = [tool, "-config", "", "-json", "-charset", "filename=UTF8",
               *["-" + k + ("" if k in formatted else "#") for k in names],
               "-AFPointsInFocus", "-AFPointsSelected", "-@", "-"]
    paths = [str(p) for p in paths if "\n" not in str(p) and "\r" not in str(p)]
    rows = {}
    for i in range(0, len(paths), 128):
        task = get_engine().current_task()
        if task and task.stale():
            break
        try:
            result = subprocess.run(command, input=("\n".join(paths[i:i+128])+"\n").encode("utf8"),
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                    timeout=45, creationflags=NO_WINDOW)
            for row in json.loads(result.stdout):
                if row.get("SourceFile"):
                    rows[os.path.normcase(row["SourceFile"])] = row
        except (OSError,ValueError,subprocess.TimeoutExpired):
            continue
    return rows


def points(data, it):
    """Return oriented normalized centres and sizes. A zero size denotes a point only."""
    def numbers(key):
        return [float(n) for n in re.findall(r"-?\d+(?:\.\d+)?", str(data.get(key, "")))]

    def number(key, default=0):
        return next(iter(numbers(key)), default)

    try:
        orientation = int(number("Orientation", it.get("orientation") or 1))
    except (ValueError, TypeError, OverflowError):
        orientation = 1
    w = number("AFImageWidth") or number("ImageWidth") or it.get("height" if orientation >= 5 else "width")
    h = number("AFImageHeight") or number("ImageHeight") or it.get("width" if orientation >= 5 else "height")
    out = []
    make = str(data.get("Make", "")).upper()
    model = str(data.get("Model", "")).upper()

    def add(x, y, a=0, b=0):
        if not (0 <= x <= 1 and 0 <= y <= 1):
            return
        if not (0 < a <= 1 and 0 < b <= 1):
            a = b = 0
        if orientation in (2, 3, 7, 8):
            x = 1-x
        if orientation in (3, 4, 6, 7):
            y = 1-y
        if orientation >= 5:
            x, y, a, b = y, x, b, a
        box = [x, y, a, b]
        if box not in out:
            out.append(box)

    # Canon AFInfo/AFInfo2 use offsets from the frame centre.
    xs, ys = numbers("AFAreaXPositions"), numbers("AFAreaYPositions")
    if w and h and xs and ys:
        widths, heights = numbers("AFAreaWidths"), numbers("AFAreaHeights")
        indices = numbers("AFPointsInFocus") or numbers("AFPointsSelected") or numbers("PrimaryAFPoint")
        for idx in indices:
            n = int(idx)
            if 0 <= n < min(len(xs), len(ys)):
                a = widths[n] if n < len(widths) else number("AFAreaWidth")
                b = heights[n] if n < len(heights) else number("AFAreaHeight")
                add(.5 + xs[n]/w, .5 + (1 if "POWERSHOT" in model else -1)*ys[n]/h, a/w, b/h)

    # Nikon and Ricoh GR. The secondary GR coordinates use a fixed 1280 x 864 frame.
    if w and h and numbers("AFAreaXPosition") and numbers("AFAreaYPosition"):
        x, y = number("AFAreaXPosition"), number("AFAreaYPosition")
        if x or y:
            add(x/w, y/h, number("AFAreaWidth")/w, number("AFAreaHeight")/h)
    if not out and "RICOH" in make and number("AFAreaXPosition1") and number("AFAreaYPosition1"):
        add(number("AFAreaXPosition1")/1280, number("AFAreaYPosition1")/864)

    # Sony playback focus location includes its own reference dimensions.
    p = numbers("FocusLocation")
    if len(p) == 4 and min(p[:2]) > 0 and any(p[2:]):
        a, b = (numbers("FocusFrameSize") + [0, 0])[:2]
        add(p[2]/p[0], p[3]/p[1], a/p[0], b/p[1])

    # OM System supplies frame, focus rectangle and/or normalized corner pairs.
    frame = numbers("AFFrameSize")
    area = numbers("AFFocusArea") or numbers("AFSelectedArea")
    if len(frame) == 2 and min(frame) > 0 and len(area) == 4 and min(area[2:]) > 0:
        x, y, a, b = area
        add((x+a/2)/frame[0], (y+b/2)/frame[1], a/frame[0], b/frame[1])
    selected = numbers("AFPointSelected")
    if not out and len(selected) == 4 and any(selected) and any(k in make for k in ("OLYMPUS","OM DIGITAL","OM SYSTEM")):
        x, y, r, b = selected
        add((x+r)/2, (y+b)/2, abs(r-x), abs(b-y))

    # Pentax K-3 III: seven words per sensor. Prefer in-focus areas to selected centres.
    if "PENTAX" in make+model or "RICOH" in make:
        areas = numbers("AFAreas")
        for flag in (4, 16):
            for offset in range(0, len(areas)-6, 7):
                fw, fh, x, y, a, b, flags = areas[offset:offset+7]
                if fw and fh and int(flags) & flag:
                    add(x/fw, y/fh, a/fw, b/fh)
            if out:
                break

    # Panasonic / Leica normalized centre. FujiFilm records pixels in the original frame.
    pos = numbers("AFPointPosition")
    if not out and len(pos) == 2 and any(pos):
        add(*pos, *(numbers("AFAreaSize") + [0, 0])[:2])
    pixel = numbers("FocusPixel") or numbers("AFPointCoordinates")
    if not out and len(pixel) == 2 and any(pixel) and w and h:
        add(pixel[0]/w, pixel[1]/h)
    return out


def score_burst(items):
    import cv2
    from itertools import islice
    faces = cv2.CascadeClassifier(cv2.data.haarcascades+"haarcascade_frontalface_default.xml")
    eyes = cv2.CascadeClassifier(cv2.data.haarcascades+"haarcascade_eye.xml")
    notes = exiftool([it["path"] for it in items])
    scores = {}
    task = get_engine().current_task()
    for it in items:
        if task and task.stale():
            return {}
        rgb = load_preview(it["path"], 1200)
        if rgb is None:
            continue
        gray=cv2.cvtColor(rgb,cv2.COLOR_RGB2GRAY)
        h,w=gray.shape
        scale=min(1,440/max(h,w))
        small=cv2.resize(gray,None,fx=scale,fy=scale)
        rois=[]
        if not faces.empty() and not eyes.empty():
            for x,y,a,b in islice(faces.detectMultiScale(small,1.15,5,minSize=(26,26)),3):
                patch=small[y:y+int(b*.65),x:x+a]
                for u,v,c,d in eyes.detectMultiScale(patch,1.15,5):
                    rois.append(gray[int((y+v)/scale):int((y+v+d)/scale),
                                     int((x+u)/scale):int((x+u+c)/scale)])
        if not rois:
            areas=it.get("af") or points(notes.get(os.path.normcase(it["path"]),{}),it)
            for x,y,a,b in areas:
                rois.append(gray[max(0,int((y-b/2)*h)):int((y+b/2)*h),
                                 max(0,int((x-a/2)*w)):int((x+a/2)*w)])
        vals=[cv2.Laplacian(r,cv2.CV_32F).var() for r in rois if r.size>32]
        scores[it["mediaId"]] = float(np.mean(vals) if vals else cv2.Laplacian(gray,cv2.CV_32F).var())
    return scores


def motion_file(path, directory):
    p=Path(path)
    mov=next((f for f in p.parent.iterdir() if f.stem.casefold()==p.stem.casefold()
              and f.suffix.lower()==".mov" and f.is_file()),None)
    if mov:
        return str(mov)
    with p.open("rb") as f:
        data=f.read(256<<20)
    start=data.rfind(b"ftyp")-4
    if start<=0 or not 8<=int.from_bytes(data[start:start+4],"big")<=512:
        raise ValueError("未找到实况视频 / No motion track")
    with tempfile.NamedTemporaryFile(dir=directory,delete=False,suffix=".mp4") as f:
        f.write(data[start:])
        return f.name


def compose(paths, cover, dest, apple=False):
    if not shutil.which("ffmpeg"):
        raise RuntimeError("需要 FFmpeg")
    with tempfile.TemporaryDirectory(dir=Path(dest).parent) as directory:
        mp4=Path(directory)/"burst.mp4"
        size=None
        for n,path in enumerate(paths):
            rgb=load_preview(path,1920)
            if rgb is None:
                raise ValueError(path)
            img=Image.fromarray(rgb)
            if size is None:
                size=(max(2,img.width//2*2),max(2,img.height//2*2))
            img.resize(size).save(Path(directory)/f"{n:06}.jpg",quality=93)
        subprocess.run(["ffmpeg","-loglevel","error","-framerate","10","-i",
                        str(Path(directory)/"%06d.jpg"),"-c:v","libx264","-pix_fmt",
                        "yuv420p","-movflags","+faststart",str(mp4)],check=True,
                       creationflags=NO_WINDOW,timeout=300)
        length=mp4.stat().st_size
        pos=paths.index(cover)*100000
        if apple:
            from app.core.live_pair import pair
            return pair(mp4,cover,dest,pos//1000)
        xml=f'''<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:Camera="http://ns.google.com/photos/1.0/camera/" xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" Camera:MotionPhoto="1" Camera:MotionPhotoVersion="1" Camera:MotionPhotoPresentationTimestampUs="{pos}"><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="{length}"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>'''
        with open(dest,"xb") as f, mp4.open("rb") as video:
            Image.fromarray(load_preview(cover,4096)).save(f,"JPEG",quality=96,xmp=xml.encode())
            shutil.copyfileobj(video,f)
    return dest


def jxl(path,edge):
    command=["ffmpeg","-v","error","-i",str(path),"-frames:v","1"]
    if edge:
        command.extend(["-vf",f"scale={edge}:{edge}:force_original_aspect_ratio=decrease"])
    command += ["-f","image2pipe","-vcodec","png","-"]
    data = subprocess.check_output(command,creationflags=NO_WINDOW,timeout=60)
    return QImage.fromData(data)
