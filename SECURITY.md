# Security and privacy

The local MCP server uses stdio. The installer does not collect credentials, install a system service or include an AI subscription. The connector does not upload scores or telemetry. The client you choose may transmit data from tool results to the model provider. Use only material you are authorised to process. See the [OpenAI privacy policy](https://openai.com/policies/privacy-policy/) and [Anthropic privacy policy](https://www.anthropic.com/legal/privacy). MuseScore Studio is a separate application with its own [privacy policy](https://musescore.org/en/privacy-policy).

Default paths are `%USERPROFILE%\.codex\config.toml`, `%USERPROFILE%\.claude.json` and `%LOCALAPPDATA%\MuseScoreMCP\1.2.0`. The client directories may be overridden by CODEX_HOME and CLAUDE_CONFIG_DIR. Close the clients first. Existing client profiles are backed up next to the original files. Keep those backups private. The working copies and backups survive removal.

Do not post credentials, private scores, full profiles or sensitive logs publicly. For a suspected security issue use private vulnerability reporting on GitHub if available, or open a minimal issue asking for private contact without disclosing details.

## Code signing policy

**Release 1.2.0 is unsigned.** No approval from a signing provider has been received. The intended provider attribution, applicable only to future releases actually accepted and signed under the programme, is “Free code signing provided by [SignPath.io](https://about.signpath.io/), certificate by [SignPath Foundation](https://signpath.org/)”.

- Committer, reviewer and release approver — [@eeethanjoly](https://github.com/eeethanjoly), repository owner.
- Changes from contributors must be reviewed before a release. The maintainer verifies the Windows workflow and the exact binary before approving a release.
- Any future signing approval applies to the connector installer built from this repository. Bundled third-party binaries keep their original signatures and licences.

Check the release page for the signature status of each version and its checksums.
