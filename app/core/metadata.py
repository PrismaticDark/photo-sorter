"""Read-only photograph metadata, executed on the engine probe lane."""
import os
import re
from pathlib import Path
from app.core.media import _exif_datetime


def details(path, kind):
    if kind == "video":
        return {}
    out = {}
    try:
        from PIL import Image
        with Image.open(path) as im:
            exif = im.getexif()
            tags = dict(exif)
            tags.update(exif.get_ifd(34665))
            for name, num in dict(make=271, serial=42033, lens=42036, iso=34855, orientation=274,
                                  mode=41986, white=41987, flash=37385, meter=37383, equiv=41989,
                                  software=305, artist=315, copyright=33432, contrast=41992,
                                  saturation=41993, sharpness=41994, style=41990).items():
                if num in tags:
                    out[name] = str(tags[num]).strip("\x00 ")[:250]
            shot = _exif_datetime(tags.get(36867) or tags.get(306))
            sub = str(tags.get(37521, tags.get(37520,""))).strip("\x00 ")
            if shot:
                out["fraction"] = sub.isdigit()
                out["shotTime"] = shot + (float("0."+sub[:6]) if sub.isdigit() else 0)
            for name,num,fmt in [("focal",37386,"{:g} mm"),("aperture",33437,"ƒ/{:g}"),
                                 ("ev",37380,"{:+.2g} EV")]:
                if num in tags:
                    out[name] = fmt.format(float(tags[num]))
            if tags.get(33434):
                t = float(tags[33434])
                out["speed"] = f"1/{round(1/t)} s" if 0 < t < 1 else f"{t:g} s"
            if tags.get(37396) and len(tags[37396]) == 4:
                x,y,w,h = tags[37396]
                out["subject"] = [x/im.width,y/im.height,w/im.width,h/im.height]
    except Exception:
        pass
    try:
        with open(path, "rb") as src:
            head = src.read(65536)
        match = re.search(rb'(?:BurstUUID|BurstID|SequenceID|BracketID|PixelShiftGroupID)[=" >:]+([\w-]{2,80})',head)
        if match:
            out["sequence"] = match[1].decode("ascii")
        if b"MotionPhoto" in head or b"MicroVideo" in head:
            out["live"] = "Motion Photo"
        if b"hdrgm:" in head or b"hdrgainmap" in head.lower() or b"urn:iso:std:iso:ts:21496" in head:
            out["hdr"] = "Gain map"
        n = head.find(b"nclx")
        if 0 < n < len(head)-8:
            out["hdr"] = {16:"PQ",18:"HLG"}.get(int.from_bytes(head[n+6:n+8],"big"),"SDR")
    except OSError:
        pass
    if Path(path).suffix.lower()==".jxl":
        try:
            import subprocess
            raw=subprocess.check_output(["ffprobe","-v","error","-show_entries",
                "stream=color_transfer,width,height","-of","json",str(path)],
                timeout=12,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
            import json
            data=json.loads(raw)["streams"][0]
            if data.get("width") and data.get("height"):
                out.update(width=data["width"],height=data["height"])
            out["hdr"]={"smpte2084":"PQ","arib-std-b67":"HLG"}.get(data.get("color_transfer"),"SDR")
        except Exception:
            pass
    out.setdefault("hdr","SDR")
    return out
