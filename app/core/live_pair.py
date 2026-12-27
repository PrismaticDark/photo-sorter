"""Create a paired JPEG and QuickTime movie from an app-generated burst clip."""
from pathlib import Path
from struct import pack,unpack_from
import subprocess
import uuid
import io
from PIL import Image
from app.core.capture import NO_WINDOW
from app.core.photo_analysis import load_preview


def words(*a):
    return pack(">"+len(a)*"I",*a)


def atom(name,*data):
    body=b"".join(data)
    return words(len(body)+8)+name+body


def metadata_track(offset,ms):
    matrix=words(65536,0,0,0,65536,0,0,0,1<<30)
    tkhd=atom(b"tkhd",words(3,0,0,2,0,ms+100,0,0,0,0),matrix,words(0,0))
    # Empty leading edit places the one metadata sample exactly on the chosen frame.
    edits=words(ms,0xffffffff,65536) if ms else b""
    elst=atom(b"elst",words(0,2 if ms else 1),edits,words(100,0,65536))
    mdhd=atom(b"mdhd",words(0,0,0,1000,100,0))
    handler=atom(b"hdlr",words(0),b"mhlrmeta",words(0,0,0),b"\x08Metadata")
    dref=atom(b"dref",words(0,1),atom(b"url ",words(1)))
    key=atom(words(1),atom(b"keyd",b"mdtacom.apple.quicktime.still-image-time"),
             atom(b"dtyp",words(0,65)))
    entry=atom(b"mebx",words(0,1),atom(b"keys",key))
    stbl=atom(b"stbl",atom(b"stsd",words(0,1),entry),atom(b"stts",words(0,1,1,100)),
              atom(b"stsc",words(0,1,1,1,1)),atom(b"stsz",words(0,9,1)),atom(b"stco",words(0,1,offset)))
    minf=atom(b"minf",atom(b"nmhd",words(0)),atom(b"dinf",dref),stbl)
    return atom(b"trak",tkhd,atom(b"edts",elst),atom(b"mdia",mdhd,handler,minf))


def pair(clip,cover,dest,ms):
    ident=str(uuid.uuid4()).upper()
    path=Path(dest)
    movie=path.with_suffix(".MOV")
    if path.exists() or movie.exists():
        raise FileExistsError("同名文件已存在 / File already exists")
    temp=Path(clip).with_name("pair.mov")
    subprocess.run(["ffmpeg","-loglevel","error","-i",str(clip),"-map","0:v:0","-c","copy",
        "-movie_timescale","1000","-movflags","use_metadata_tags",
        "-metadata","com.apple.quicktime.content.identifier="+ident,str(temp)],
        check=True,timeout=120,creationflags=NO_WINDOW)
    raw=temp.read_bytes()
    pos=0
    while pos+8<=len(raw) and raw[pos+4:pos+8]!=b"moov":
        size=unpack_from(">I",raw,pos)[0]
        if size<8:
            raise ValueError("Unexpected atom")
        pos+=size
    if pos>=len(raw) or pos+unpack_from(">I",raw,pos)[0]!=len(raw):
        raise ValueError("Expected trailing moov")
    body=bytearray(raw[pos+8:])
    if body[4:8]==b"mvhd":
        body[unpack_from(">I",body,0)[0]-4:unpack_from(">I",body,0)[0]]=words(3)
    video=raw[:pos]+atom(b"mdat",atom(words(1),b"\xff"))+atom(b"moov",body,metadata_track(pos+8,ms))
    # Apple MakerNote IFD, big endian. The ASCII identifier is relative to the note.
    note=b"Apple iOS\0\0\1MM"+pack(">HHHIII",1,17,2,37,32,0)+ident.encode()+b"\0"
    exif=Image.Exif()
    exif[34665]={37500:note}
    still=io.BytesIO()
    Image.fromarray(load_preview(cover,4096)).save(still,"JPEG",quality=96,exif=exif)
    with path.open("xb") as photo:
        with movie.open("xb") as mov:
            photo.write(still.getvalue())
            mov.write(video)
    return str(path)+" + MOV"
