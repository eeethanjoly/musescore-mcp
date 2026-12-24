"""Range les captures sous leur nom, en JPEG."""
import json, pathlib, re, subprocess, sys

source, target = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
target.mkdir(parents=True, exist_ok=True)
try:
    tests = json.loads((source / "manifest.json").read_text())
except OSError as e:
    sys.exit(f"Pas de captures : {e}")
seen = {}
for test in tests:
    for a in test.get("attachments", []):
        file = source / a["exportedFileName"]
        name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}", "", pathlib.Path(a.get("suggestedHumanReadableName", file.name)).stem)
        name = re.sub(r"[^\w-]+", "-", name)[:80]
        seen[name] = seen.get(name, 0) + 1
        if seen[name] > 1: name += f"-{seen[name]}"
        if file.suffix.lower() in (".png", ".jpg", ".jpeg", ".heic"):
            subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "60", "-Z", "1300", str(file), "--out", str(target / f"{name}.jpg")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        elif file.suffix.lower() in (".txt", ".log"):
            (target / f"{name}{file.suffix}").write_bytes(file.read_bytes()[:400_000])
print(sum(seen.values()), "pièces")
