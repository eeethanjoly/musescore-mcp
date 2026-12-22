"""Windows-only acceptance test. Never uses the operator's client profiles."""
from pathlib import Path
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import tomllib

installer = Path("release/Installer.exe").resolve(strict=True)
exe = Path(sys.argv[1]).resolve(strict=True)
if not __debug__ or exe.name.lower() != "musescore4.exe":
    raise ValueError("Provide the full path to MuseScore4.exe")
with tempfile.TemporaryDirectory(prefix="MCP Étude ") as temp:
    # Expand Windows short names without changing the server link policy.
    root = Path(temp).resolve(strict=True)
    temp = str(root)
    for folder in ("Local","Roaming","Temp",".codex",".claude"):
        (root/folder).mkdir()
    env = {k:v for k,v in os.environ.items() if not k.upper().startswith(
        ("CODEX","CLAUDE","OPENAI","ANTHROPIC","NODE_","GITHUB_","GH_","MCP_","MUSESCORE_","ACTIONS_"))}
    env.update(USERPROFILE=temp, HOME=temp, LOCALAPPDATA=str(root/"Local"), APPDATA=str(root/"Roaming"),
               TEMP=str(root/"Temp"), TMP=str(root/"Temp"), CODEX_HOME=str(root/".codex"), CLAUDE_CONFIG_DIR=temp)
    # Force the manual path prompt even when MuseScore is in Program Files.
    for key in ["PROGRAMW6432","PROGRAMFILES"]:
        env[key]=str(root)
    cfg = root/".codex/config.toml"
    claude = root/".claude.json"
    cfg.write_text('[mcp_servers.other]\ncommand = "example.exe"\n', encoding="utf-8")
    claude.write_text('{"mcpServers":{"other":{"command":"example.exe"}},"test":"école","number":1234567890123456789}',encoding="utf-8")
    initial = cfg.read_bytes(), claude.read_bytes()
    def menu(*entries, status=0):
        result = subprocess.run([installer],cwd=root, env=env, input="\n".join([*entries,"",""]),
            text=True,encoding="utf-8",errors="replace",stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=1300, creationflags=subprocess.CREATE_NO_WINDOW)
        print(result.stdout.replace(temp,"<test>"),flush=True)
        assert result.returncode == status
        return result.stdout
    def snapshot():
        return {p.relative_to(root):hashlib.sha256(p.read_bytes()).digest()
                for p in (root/"MuseScore MCP").rglob("*") if p.is_file()}
    assert "Annulé" in menu("2",str(exe),"n")
    assert initial == (cfg.read_bytes(),claude.read_bytes())
    claude.write_text('{"mcpServers":{"musescore":{"command":"unrelated.exe"}}}',encoding="utf-8")
    assert "autre entrée" in menu("1",status=1)
    assert cfg.read_bytes() == initial[0]
    claude.write_bytes(initial[1])
    output = menu("1",str(exe),"o")
    assert "17 outils" in output and "96 notes" in output and "Installation terminée" in output
    installed = root/"Local/MuseScoreMCP/1.2.0"
    cod = tomllib.loads(cfg.read_text(encoding="utf-8"))["mcp_servers"]
    cl = json.loads(claude.read_bytes())
    assert cl["number"] == 1234567890123456789 and cl["test"] == "école"
    for profiles in [cod,cl["mcpServers"]]:
        assert profiles["other"] == {"command":"example.exe"}
        assert Path(profiles["musescore"]["command"]) == installed/"node.exe"
        assert Path(profiles["musescore"]["args"][0]) == installed/"build/mcp/server.js"
    checked = menu("4")
    assert "Codex : configuré" in checked and "Claude : configuré" in checked
    before = snapshot()
    assert before and any(p.suffix == ".mscz" for p in before)
    assert "Désinstallation terminée" in menu("5","o")
    assert before == snapshot() and not installed.exists()
    assert cfg.read_bytes() == initial[0] and json.loads(claude.read_bytes()) == json.loads(initial[1])
    for f, old in zip((cfg,claude),initial):
        assert any(p.read_bytes()==old for p in f.parent.glob(f.name+".avant-musescore-*.bak"))
    print("OK - Windows x64, 17 tools, 96 notes, profiles, rollback, backups and scores.")
