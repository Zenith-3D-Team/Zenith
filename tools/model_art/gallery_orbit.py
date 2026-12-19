"""Build the private two-model review. The installable ZIP contains only the pack."""
import argparse
import json
from pathlib import Path
import subprocess
import zipfile

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).parent
NAMES = {"silo": "rocket-silo", "cargo": "rocket-silo-rocket"}
LABELS = ("before", "after")
VIEWS = ("rear", "top", "detail", "mechanism", "wire", "gameplay")
CLIPS = ("original", "working", "comparison", "north", "factory", "mechanism", "inspection")


def read(root, name):
    return json.loads((root / (name + ".json")).read_text(encoding="utf-8-sig"))


def check_png(path):
    with Image.open(path) as im:
        if im.size != (1920, 1080):
            raise ValueError(f"Unexpected image size in {path.name}")
        im.verify()


def movie(path):
    data = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", "stream=width,height,avg_frame_rate,nb_frames,duration",
        "-of", "json", str(path)]))["streams"][0]
    if (data["width"], data["height"], data["avg_frame_rate"]) != (1920,1080,"60/1"):
        raise ValueError(f"Unexpected video format in {path.name}")
    return int(data["nb_frames"])


def compare(root):
    # Crop equal regions from matched frames, retaining the entire silhouette.
    output = Image.new("RGB", (1928,1080), "#b19056")
    for i, key in enumerate(("original-raised", "raised")):
        with Image.open(root / "launch" / (key+".png")) as im:
            output.paste(im.crop((480,0,1440,1080)), (i*968,0))
    output.save(root / "Waiting.jpg", quality=96, subsampling=0)


def compare_clip(left, right, output):
    subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(left),
        "-i", str(right), "-filter_complex",
        "[0:v]crop=960:1080[l];[1:v]crop=960:1080[r];"
        "[l][r]hstack=shortest=1,drawbox=x=959:y=0:w=2:h=ih:color=0x624e37:t=fill",
        "-c:v", "h264_nvenc", "-preset", "p5", "-cq", "17", "-b:v", "0",
        "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(output)
    ], check=True)


def check_model(root, data, slot, name):
    folder = root / name
    mem = read(folder,"memory")
    for label in LABELS:
        disk = data[label][slot]
        surfaces = read(folder,label+"-import")["surfaces"]
        disk["imported"] = sum(s["triangles"] for s in surfaces)
        disk["lod"] = mem[label]["triangles_by_px_per_tile"]
        disk["bytes"] = mem[label]["texture_bytes"]
        if label == "after":
            if disk["triangles"] != disk["imported"] or disk["triangles"] != disk["lod"]["256"]:
                raise ValueError("Stale import or LOD record for "+name)
            if not all(all(s[k] for k in ("use_albedo_tex","use_normal_tex","use_orm_tex","tangent"))
                       and s["occlusion_mode"] == 1 for s in surfaces):
                raise ValueError("Missing texture binding for "+name)
        check_png(folder / (label+".png"))
        for view in VIEWS:
            check_png(folder / (("before-" if label=="before" else "")+view+".png"))
    data["bench"][slot] = read(folder,"metrics")
    data["references"][slot] = (folder/"local-reference.png").is_file()


def package(root):
    pack = ROOT / "model-packs" / "foundry-orbital"
    files = ["pack.json", *(n+".glb" for n in NAMES.values())]
    with zipfile.ZipFile(root/"Foundry-Orbital.zip","w",zipfile.ZIP_DEFLATED) as z:
        for name in files:
            z.write(pack/name,name)
    with zipfile.ZipFile(root/"Foundry-Orbital.zip") as z:
        if sorted(z.namelist()) != sorted(files) or z.testzip() is not None:
            raise ValueError("Pack integrity check failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root",type=Path)
    parser.add_argument("--compare",action="store_true",help="Encode matched 1080p A/B clip")
    args = parser.parse_args()
    root = args.root
    data = read(root,"orbit-check")
    if data["after"]["status"] != "PASS":
        raise SystemExit("Fix clearance failures before building the review.")
    if args.compare:
        launch = root / "launch"
        compare_clip(launch/"original.mp4", launch/"working.mp4", launch/"comparison.mp4")
        service = root / "rocket-silo"
        compare_clip(service/"fan/mechanism.mp4", service/"lift/mechanism.mp4", service/"service.mp4")
    data.update(bench={"pair":read(root,"orbital-metrics")},references={},textures=read(root,"memory"))
    for slot,name in NAMES.items():
        check_model(root,data,slot,name)
    files = ["launch/"+k for k in CLIPS]+[name+"/turntable" for name in NAMES.values()]
    files.append("rocket-silo/service")
    lengths = {f:movie(root/(f+".mp4")) for f in files}
    for key in CLIPS:
        if key=="comparison":
            if lengths["launch/comparison"]!=lengths["launch/working"]:
                raise ValueError("Comparison length mismatch")
            continue
        log = read(root,"launch/"+key)
        if log["test"] or log["frames"] != lengths["launch/"+key]:
            raise ValueError("Video capture incomplete for "+key)
        if key=="north":
            data["marks"] = log["marks"]
            for mark in data["marks"]:
                check_png(root/"launch"/(mark+".png"))
        if key in ("working","original"):
            for mark in log["marks"]:
                check_png(root/"launch"/(mark+".png"))
    compare(root)
    package(root)
    html = (HERE/"orbit.html").read_text(encoding="utf-8-sig")
    html = html.replace("__DATA__",json.dumps(data,allow_nan=False).replace("</","<\\/"))
    (root/"index.html").write_text(html,encoding="utf-8")
    print(len(files),"videos,",sum(lengths.values()),"frames. Verified 1080p60 and pack contents.")


if __name__ == "__main__":
    main()
