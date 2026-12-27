"""Read Nikon Picture Control parameters for JSON export."""
import json
import subprocess

from app.core.capture import NO_WINDOW, TOOL


def extract(source,dest):
    if not TOOL:
        raise RuntimeError("ExifTool required")
    data=json.loads(subprocess.check_output([TOOL,"-config","","-j","-PictureControl*","-Contrast",
            "-Sharpness","-Saturation","-Clarity",source],timeout=15,creationflags=NO_WINDOW))[0]
    if not data.get("PictureControlName"):
        raise ValueError("没有可读取的机内配方 / No Picture Control data")
    with open(dest,"x",encoding="utf8") as f:
        json.dump(data,f,indent=2,ensure_ascii=False)
    return dest
