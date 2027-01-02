"""One RGB rendering path shared by interactive previews and full-resolution exports."""
from functools import lru_cache
from pathlib import Path
import os
import re
import shutil
import tempfile
import numpy as np
from PIL import Image, ImageEnhance, ImageFilter, ImageOps
from PySide6.QtGui import QImage
from PySide6.QtCore import Qt
from app.core.decoder import decode_image
from app.core.library import identity
from app.core.pipeline import publish_file

LOOKS=["Original","Chrome","Warm Film","Nordic","Mono","Faded","Velvia"]
NEUTRAL=dict(filter="Original", light=0, curve=[0,64,128,192,255], angle=0,
             rotation=0, crop=[0,0,1,1])


def from_qimage(q):
    if not q or q.isNull():
        raise ValueError("解码失败 / Decode failed")
    q=q.convertToFormat(QImage.Format_RGB888)
    return Image.frombytes("RGB",(q.width(),q.height()),bytes(q.constBits()),"raw","RGB",q.bytesPerLine())


def to_qimage(im):
    rgb=im.convert("RGB")
    return QImage(rgb.tobytes(),rgb.width,rgb.height,rgb.width*3,QImage.Format_RGB888).copy()


@lru_cache(maxsize=6)
def lut(path,stamp):
    p=Path(path)
    ext=p.suffix.lower()
    if p.stat().st_size>100<<20:
        raise ValueError("LUT > 100 MB")
    if ext==".png":
        with Image.open(p) as hald:
            n=round((hald.width*hald.height)**(1/3))
            if hald.width!=hald.height or n**3!=hald.width**2 or not 2<=n<=128:
                raise ValueError("Invalid Hald CLUT")
            return ImageFilter.Color3DLUT(n,np.asarray(hald.convert("RGB"),dtype=np.float32).reshape(-1)/255)
    rows=[]
    low=np.zeros(3)
    high=np.ones(3)
    n=0
    for line in p.read_text(encoding="utf-8-sig",errors="replace").splitlines():
        cols=line.partition("#")[0].split()
        if not cols:
            continue
        if cols[0]=="LUT_3D_SIZE":
            n=int(cols[1])
        elif cols[0]=="DOMAIN_MIN":
            low=np.asarray(cols[1:],float)
        elif cols[0]=="DOMAIN_MAX":
            high=np.asarray(cols[1:],float)
        elif len(cols)==3:
            try:
                rows.append(tuple(map(float,cols)))
            except ValueError:
                pass
    n=n or round(len(rows)**(1/3))
    if not 2<=n<=128 or n**3!=len(rows):
        raise ValueError("需要 3D LUT / Unsupported table")
    table=np.asarray(rows,dtype=np.float32)
    if not np.isfinite(table).all() or np.any(low!=0) or np.any(high!=1):
        raise ValueError("Unsupported LUT domain")
    if ext==".3dl":
        table=table.reshape(n,n,n,3).transpose(2,1,0,3)
    if ext in (".vlt",".3dl") and table.max()>2:
        table/=2**int(np.ceil(np.log2(table.max()+1)))-1
    return ImageFilter.Color3DLUT(n,table.ravel())


def render(original, settings, profiles):
    cfg={**NEUTRAL,**settings}
    im=original
    rot=int(cfg["rotation"])%4
    if rot:
        im=im.transpose([None,Image.Transpose.ROTATE_270,Image.Transpose.ROTATE_180,
                         Image.Transpose.ROTATE_90][rot])
    if cfg["angle"]:
        im=im.rotate(-float(cfg["angle"]),resample=Image.Resampling.BICUBIC)
    x,y,r,b=cfg["crop"]
    if not 0<=x<r<=1 or not 0<=y<b<=1:
        raise ValueError("Invalid crop")
    if [x,y,r,b]!=NEUTRAL["crop"]:
        im=im.crop((int(im.width*x),int(im.height*y),round(im.width*r),round(im.height*b)))
    if im.width==0 or im.height==0:
        raise ValueError("Empty crop")
    name=cfg["filter"]
    gain=2.0**float(cfg["light"])
    curve=np.interp(np.arange(256)*gain,NEUTRAL["curve"],cfg["curve"])
    tint,sat,contrast={
        "Warm Film":((1.09,1,.88),.9,1.06), "Nordic":((.91,1.01,1.09),.72,1.08),
        "Chrome":((1.04,1,.97),1.15,1.23), "Mono":((1,1,1),0,1.16),
        "Velvia":((1.02,1.03,1),1.48,1.1), "Faded":((1.06,.99,.95),.76,.79)
    }.get(name,((1,1,1),1,1))
    table=np.concatenate([np.clip((curve*c-128)*contrast+128,0,255) for c in tint])
    im=im.point(table.round().astype(int).tolist())
    if sat!=1:
        im=ImageEnhance.Color(im).enhance(sat)
    if name not in LOOKS:
        path=next((p for p in profiles if Path(p).stem==name),None)
        if not path:
            raise ValueError("Missing LUT: "+name)
        im=im.filter(lut(path,Path(path).stat().st_mtime_ns))
    return im


def preview(path,q,settings,profiles,wall=False,hdr=False,hist_only=False):
    if not q or q.isNull():
        q=decode_image(path,1600)
    if not q or q.isNull():
        return None
    if hist_only and max(q.width(),q.height())>650:
        q=q.scaled(650,650,Qt.KeepAspectRatio,Qt.SmoothTransformation)
    q=q.scaledToWidth(1600) if q.width()>1600 else q
    if q.height()>1600:
        q=q.scaledToHeight(1600)
    original=from_qimage(q)
    if hdr:
        original=hdr_preview(path,original)
    if wall:
        # Keep the preview batch near 32 MiB even for large LUT libraries.
        edge = min(720, int((8_000_000 / (len(LOOKS) + len(profiles))) ** .5))
        original.thumbnail((edge, edge))
        previews = {name: to_qimage(render(original, dict(settings, filter=name), profiles))
                    for name in LOOKS}
        for path in profiles:
            name = Path(path).stem
            try:
                previews[name] = to_qimage(render(original, dict(settings, filter=name), profiles))
            except (OSError, ValueError, IndexError, OverflowError):
                # A missing or damaged imported LUT must not disable the built-in looks.
                continue
        return previews
    im=render(original,settings,profiles) if settings else original
    image=to_qimage(im) if not hist_only and (settings or hdr) else None
    im.thumbnail((650,650))
    hist=np.array(im.histogram()).reshape(3,256)
    # Three colour samples from the lower frame tint the glass edge without blurring the photo.
    edge = im.crop((0, im.height*2//3, im.width, im.height)).resize((3,1), Image.Resampling.BOX)
    tones = ["#%02x%02x%02x" % edge.getpixel((i,0)) for i in range(3)]
    return image,dict(tones=tones,bins=(np.sqrt(hist/max(1,hist.max()))).round(4).tolist(),
                      low=bool(hist[:,0].max()>im.width*im.height*.001),
                      high=bool(hist[:,-1].max()>im.width*im.height*.001))


def folder_name(name):
    value=re.sub(r'[\x00-\x1f<>:"/\\|?*]',"_",name).strip(" .")[:80].rstrip(" .")
    if not value or re.match(r"^(con|prn|aux|nul|com\d|lpt\d)(\.|$)",value,re.I):
        value="_"+value
    return value


def export_files(entries,dest,bake,profiles):
    """复制/导出条目并汇总结果。单个文件失败不会中断其余文件。"""
    root=Path(dest).resolve()
    count=renamed=0
    failed=[]
    for it, settings, tags in entries:
        path=Path(it["path"])
        try:
            if identity(path)!=it["_stamp"]:
                raise ValueError("文件已改变 / Changed")
            render_jpeg=bake and it["kind"]!="video"
            im=None
            if render_jpeg:
                im=render(from_qimage(decode_image(path,None)),settings,profiles)
            name=path.stem+".jpg" if render_jpeg else path.name
            for tag in tags or [None]:
                folder=(root/folder_name(tag)) if tag else root
                if not folder.resolve().is_relative_to(root):
                    raise ValueError("Invalid output directory")
                folder.mkdir(exist_ok=True)
                with tempfile.NamedTemporaryFile(dir=folder,delete=False,suffix=".part") as f:
                    temp=Path(f.name)
                try:
                    if im is not None:
                        im.save(temp,format="JPEG",quality=96,subsampling=0)
                    else:
                        shutil.copyfile(path,temp)
                        st = path.stat()
                        os.utime(temp, ns=(st.st_atime_ns, st.st_mtime_ns))
                    if identity(path)!=it["_stamp"]:
                        raise ValueError("文件已改变 / Changed")
                    target=folder/name
                    n=1
                    while True:
                        try:
                            publish_file(temp, target)
                            break
                        except FileExistsError:
                            target=folder/(Path(name).stem+f"-{n}"+Path(name).suffix)
                            n+=1
                    if n>1:
                        renamed+=1
                    count+=1
                finally:
                    temp.unlink(missing_ok=True)
        except Exception as exc:
            failed.append([path.name,str(exc)])
    return dict(count=count,renamed=renamed,failed=failed,dest=str(root))


def raw_matches(jpegs,source):
    """在 source 下递归查找与 jpegs（小写 stem 集合）同名的 RAW 文件。"""
    from app.core.media import RAW_EXTS
    found={}
    stack=[Path(source)]
    while stack:
        folder=stack.pop()
        try:
            entries=os.scandir(folder)
        except OSError:
            continue
        with entries:
            for entry in entries:
                try:
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(Path(entry.path))
                    elif entry.is_file(follow_symlinks=False):
                        p=Path(entry.path)
                        if p.suffix.lower() in RAW_EXTS and p.stem.casefold() in jpegs:
                            found[p]=identity(p)
                except OSError:
                    continue
    return [[str(p),stamp] for p,stamp in found.items()]


def recover(jpegs,source,dest):
    found=raw_matches(jpegs,source)
    if not found:
        return "未找到匹配的 RAW / No matches"
    result=export_files([(dict(path=p,kind="raw",_stamp=stamp),{},[]) for p,stamp in found],
                        dest,False,[])
    return "已导出 / Exported %d  ·  %s" % (result["count"],result["dest"])

def hdr_preview(path,base):
    """Compress scene highlights for the 8-bit Qt surface. No claim of HDR scan-out."""
    import io
    import subprocess
    try:
        p=Path(path)
        if p.suffix.lower() in (".jpg",".jpeg"):
            with Image.open(p) as src:
                if getattr(src,"n_frames",1)<2:
                    return base
                src.seek(1)
                xmp=src.info.get("xmp",b"")
                def param(k,default):
                    m=re.search(rb'hdrgm:'+k+rb'="([-+0-9.]+)"',xmp)
                    return float(m[1]) if m else default
                gain=param(b"GainMapMax",0)
                if not gain:
                    return base
                g=np.asarray(src.convert("RGB").resize(base.size),dtype=np.float32)/255
                rgb=np.asarray(base,dtype=np.float32)/255
                boost=param(b"GainMapMin",0)+(gain-param(b"GainMapMin",0))*g**(1/max(.01,param(b"Gamma",1)))
                linear=rgb**2.2*2**np.clip(boost,-4,10)
                mapped=(linear*(1+linear/2**(2*gain))/(1+linear))**(1/2.2)
                return Image.fromarray(np.uint8(np.clip(mapped,0,1)*255))
        if shutil.which("ffmpeg"):
            filt=("zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,"
                  "tonemap=tonemap=mobius:desat=0,zscale=t=bt709:m=bt709:r=full,"
                  f"scale={base.width}:{base.height},format=rgb24")
            out=subprocess.check_output(["ffmpeg","-v","error","-i",str(p),"-frames:v","1",
                  "-vf",filt,"-vcodec","png","-f","image2pipe","-"],stderr=subprocess.DEVNULL,
                  timeout=20,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
            return Image.open(io.BytesIO(out)).convert("RGB")
    except Exception:
        pass
    return base


def edited_thumb(path,edit,profiles):
    return to_qimage(render(from_qimage(decode_image(path,440)),edit,profiles))


def atlas(path):
    """Pack blue slices in rows of 16. Hardware interpolates red and green."""
    data=lut(path,Path(path).stat().st_mtime_ns)
    n=data.size[0]
    pixels=np.zeros((((n+15)//16)*16,n,n,3),np.uint8)
    pixels[:n]=np.clip(np.array(data.table).reshape(n,n,n,3)*255+.5,0,255).astype(np.uint8)
    image=pixels.reshape(-1,16,n,n,3).transpose(0,2,1,3,4).reshape(-1,16*n,3)
    return n,to_qimage(Image.fromarray(image))

