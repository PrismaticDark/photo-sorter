"""Encode linear scRGB for transport through Qt Quick's ordinary RGBA8 texture cache."""
from pathlib import Path
import re
import subprocess
import numpy as np
from PIL import Image, ImageOps
from app.core.develop import to_qimage
from app.core.capture import NO_WINDOW, TOOL


def gainmap(path):
    with Image.open(path) as im:
        primary=ImageOps.exif_transpose(im).convert("RGB")
        primary.thumbnail((3840,2160))
        im.seek(1)
        xml=im.info.get("xmp",b"")
        def value(key,default):
            m=re.search(rb'hdrgm:'+key+rb'="([-+0-9.]+)"',xml)
            return float(m[1]) if m else default
        hi=value(b"GainMapMax",0)
        if not 0<hi<20:
            raise ValueError("无法解析增益图 / Unsupported gain map")
        lo=value(b"GainMapMin",0)
        gamma=value(b"Gamma",1)
        g=np.asarray(im.convert("RGB").resize(primary.size),np.float32)/255
        base=np.asarray(primary,np.float32)/255
        linear=np.where(base<.04045,base/12.92,((base+.055)/1.055)**2.4)
        gain=lo+(hi-lo)*g**(1/max(.01,gamma))
        return (linear+value(b"OffsetSDR",1/64))*np.exp2(gain)-value(b"OffsetHDR",1/64)


def decode(path,transfer):
    if transfer=="Gain map":
        linear=gainmap(path)
    else:
        args=["ffmpeg","-v","error"]
        raw=None
        if Path(path).suffix.lower()==".cr3" and TOOL:
            raw=subprocess.check_output([TOOL,"-config","","-b","-JpgFromRaw",path],
                                        creationflags=NO_WINDOW,timeout=25)
            if b"ftyp" not in raw[:48]:
                raise ValueError("CR3 未提供可解码的 HDR HEIF / Missing HDR HEIF")
        tf="smpte2084" if transfer=="PQ" else "arib-std-b67"
        filt=(f"scale=2560:1440:force_original_aspect_ratio=decrease,pad=2560:1440:(ow-iw)/2:(oh-ih)/2,"
              f"zscale=tin={tf}:t=linear:p=bt709:npl=80,format=gbrpf32le")
        payload=subprocess.run(args+["-i","pipe:0" if raw else path,"-frames:v","1","-vf",filt,
                                 "-pix_fmt","gbrpf32le","-f","rawvideo","-"],input=raw,
                                 stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                                 timeout=35,creationflags=NO_WINDOW)
        if len(payload.stdout)!=2560*1440*12:
            raise ValueError("HDR 解码失败 / Unsupported HDR stream")
        linear=np.frombuffer(payload.stdout,"<f4").reshape(3,1440,2560)[[2,0,1]].transpose(1,2,0)
    # Inverse transfer is performed by the fragment shader into an FP16 swapchain.
    enc=np.log2(1+np.clip(linear,0,31))/5
    return to_qimage(Image.fromarray(np.uint8(enc*255+.5)))
