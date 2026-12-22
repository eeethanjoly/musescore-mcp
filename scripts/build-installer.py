"""Build the offline Windows installer from a clean npm ci and npm run build.
Requires Windows x64, official Node 24.20.0, Python 3.11+ and .NET Framework 4.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
OUT = ROOT / "release"
OUT.mkdir(exist_ok=True)
target = OUT / "Installer.exe"
if target.exists():
    raise SystemExit("Move the previous Installer.exe before rebuilding.")
node = Path(shutil.which("node.exe")).resolve()
if subprocess.check_output([node, "-v"]).strip() != b"v24.20.0":
    raise SystemExit("Use Node.js 24.20.0 x64")
subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
    "$ErrorActionPreference='Stop';Import-Module ($PSHOME+'\\Modules\\Microsoft.PowerShell.Security\\Microsoft.PowerShell.Security.psd1');if((Get-AuthenticodeSignature -LiteralPath $env:MCP_NODE_TO_CHECK).Status -ne 'Valid'){exit 1}"],
    env={**os.environ, "MCP_NODE_TO_CHECK": str(node)}, check=True)
compiler = Path(os.environ["SystemRoot"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
license_path = node.parent / "LICENSE"
if not license_path.exists():
    license_path = node.parent / "LICENSE.txt"
if not license_path.exists():
    license_path = Path(os.environ["NODE_LICENSE"])
if b"Copyright Node.js" not in license_path.read_bytes():
    raise ValueError("Missing official Node.js LICENSE")

def sha(path):
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()

with tempfile.TemporaryDirectory(prefix="mcp-build-") as work:
    folder = Path(work)
    payload = folder / "programme.zip"
    manifest = folder / "fichiers.json"
    files = {}
    packages = json.loads(Path("package-lock.json").read_bytes())["packages"]
    with zipfile.ZipFile(payload, "x", zipfile.ZIP_DEFLATED, compresslevel=5) as z:
        def add(f, name=None):
            f = Path(f)
            key = name or f.as_posix()
            if key in files or ":" in key or ".." in key.split("/") or key.startswith("/") or f.is_symlink():
                raise ValueError(key)
            data = f.read_bytes()
            files[key] = hashlib.sha256(data).hexdigest()
            item = zipfile.ZipInfo(key)
            item.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(item, data)
        for f in ["demarrer.mjs","LICENSE","package.json","build/revision.json","examples/simple.mscz","docs/Guide.html"]:
            add(f)
        add(license_path, "Notices/Node-LICENSE.txt")
        for d in ("mcp","shared","service"):
            for f in sorted(Path("build", d).glob("*.js")):
                if not Path("src",d,f.stem + ".ts").is_file():
                    raise ValueError(f)
                add(f)
        for f in sorted(Path("installer/Notices").glob("*")):
            if f.suffix in (".txt", ".zip"):
                add(f, "Notices/" + f.name)
        for name, pkg in sorted(packages.items()):
            if not name or pkg.get("dev"):
                continue
            root = Path(name)
            if not (root/"package.json").is_file():
                if pkg.get("optional"):
                    continue
                raise ValueError(name)
            if not name.startswith("node_modules/") or not root.resolve().is_relative_to(ROOT/"node_modules"):
                raise ValueError(name)
            for f in sorted(root.rglob("*")):
                rel = f.relative_to(root)
                if not f.is_file() or "node_modules" in rel.parts or set(rel.parts).intersection(
                    {"test","tests","fixtures","benchmarks","__tests__","examples",".github"}):
                    continue
                if f.name.endswith((".ts",".map",".d.cts",".d.mts")):
                    continue
                add(f)
    if not any(n.endswith(".node") and "canvas-win32-x64" in n for n in files):
        raise SystemExit("Windows canvas dependency missing")
    manifest.write_text(json.dumps(files,sort_keys=True),encoding="utf-8")
    script = folder / "installation.mjs"
    src = Path("installer/installation.mjs").read_text(encoding="utf-8")
    for slot,path in [("NODE",node),("MANIFEST",manifest),("PAYLOAD",payload)]:
        src = src.replace("__" + slot + "__",sha(path))
    script.write_text(src,encoding="utf-8",newline="\n")
    resources = [node, manifest, payload, script]
    lines = "\n".join('            Extract(dir, "' + p.name + '", "' + sha(p) + '");' for p in resources)
    cs = folder / "Installer.cs"
    cs.write_text(Path("installer/Installer.cs").read_text(encoding="utf-8").replace("// EMBED",lines),encoding="utf-8-sig")
    subprocess.run([compiler, "/nologo", "/target:exe", "/platform:x64", "/optimize+",
                    "/out:"+str(target)] + ["/resource:"+str(p)+","+p.name for p in resources]+[cs],check=True)
    print("Installer.exe",target.stat().st_size,"bytes,",len(files),"files")
