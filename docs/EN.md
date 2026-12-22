# MuseScore MCP · Quick start

[Français](../README.md) · [Download the Windows x64 installer](https://github.com/eeethanjoly/musescore-mcp/releases/download/v1.2.0/Installer.exe) · [Build from source](BUILD.md)

Work on a local copy of a score with Codex or Claude Code. The server offers 17 tools for inspection, edits, layout, history, review and export. The installer and tool descriptions are in French. You can ask your assistant in English.

1. Install [MuseScore Studio 4](https://musescore.org/en/download) and open it once. Set up your own local Codex or Claude Code client. Close the clients.
2. Run **Installer.exe**. Version 1.2.0 is unsigned. Verify the source and keep Windows protection enabled. Node.js is bundled.
3. Enter **1** for both clients, **2** for Codex or **3** for Claude Code. If prompted, paste the full path to MuseScore4.exe. Review the paths. Type **O** for yes and press Enter. Wait for the 96-note round trip to finish.
4. Restart your client and open a fresh conversation. Try the following requests one by one.

> Use the MuseScore connector to locate the 96-note piano exercise. Show the first page and read the first note of the top staff in bar 2.

> Preview changing only that G5 to A5. Keep its duration. Wait for approval.

> Apply the change to the working copy. Compare both versions and export a PDF.

Place a duplicate of your own score in `%USERPROFILE%\MuseScore MCP\Entrees` and ask the assistant to import it using the full path. Keep a backup of `%USERPROFILE%\MuseScore MCP\Copies`. Your AI client may send score data to a remote model. See [privacy and security](../SECURITY.md).

Run the installer again and choose **4** to check local registration or **5** to remove the connector from both clients. Scores and backup files are retained. For version 1.1.1, back up your work and use option 5 of the previous installer first.

Independent project. MuseScore Studio and AI clients are supplied separately.
