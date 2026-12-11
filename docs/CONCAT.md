# Concat video editing from Antigravity Go

Antigravity Go's agent can cut video with [Concat](https://github.com/dwicao/Concat)
(the free, open-source editor) through Concat's built-in MCP server. Every
Concat tool is reachable - project/media management, cutting, titles and
shapes, captions (hand-written, imported `.srt`, and auto-transcribed),
animations and keyframes, the full effect/filter/audio/transition catalogue,
background removal, stabilization, voice isolation, speed curves, text-to-speech,
reverse, freeze frames, preview frames and export. The agent discovers the
workflow from the bundled `/concat-video-editing` skill.

## How it connects

Concat speaks MCP over **stdio** (`concat --mcp`). Antigravity Go bridges
that to the transports its backends use, the same way it already bridges
Phone Control:

1. **HTTP bridge (primary).** `ConcatMcpServer` (Kotlin) listens on
   `127.0.0.1` with a per-session bearer token and proxies
   `tools/list` / `tools/call` to a long-lived `concat --mcp headless`
   subprocess. The bridge is registered as the `concat` entry in
   `$HOME/.gemini/config/mcp_config.json` **and** in the ACP
   `session/new` `mcpServers` list, so the native `agy` agent gets the
   tools directly.
2. **OpenAI-compat turns** probe the same bridge via `McpHttpClient` at
   turn start and expose its tools as `concat__<tool>` functions beside
   `run_command` / `read_file` / `edit_file`. Read-only tools skip the
   approval card; everything that mutates a project asks first unless
   permissions were skipped for the turn.
3. **Stdio fallback.** When the bridge socket cannot start but a binary
   was located, the `mcp_config.json` entry is the stdio form instead
   (`command` + `args: ["--mcp", "headless"]` + `env`), which a
   desktop `agy` or another MCP client spawns itself.

Registration is automatic and refreshed every turn: when a usable
`concat` binary is found the `concat` entry is written; when none is
found a previously-managed `concat` entry is removed (other servers'
entries are never touched). The bridge starts lazily at that same
moment, so there is no toggle to miss. Customizations → **MCP Servers**
lists the live `concat` endpoint like any other server.

## Installing Concat where the agent runs

**Easiest: Settings → Runtime Setup → Concat video editing (MCP) →
Install Concat.** That downloads the standalone bundle
(`Concat-<version>-mcp-android-arm64.zip`: `bin/concat-mcp` plus the
libraries it needs) from the Concat GitHub release, verifies it against
the release's `SHA256SUMS`, and installs it into the app's private
storage (`$HOME/concat/`). Update and Remove live on the same card.
No terminal, no manual copying.

The binary must be executable by the Antigravity Go process on the same
device (or, for SSH Remote Hosts, on the PC - see below). Antigravity
Go looks, in order:

1. `"binary"` from `$HOME/.gemini/config/concat_mcp.json` (below);
2. the installed bundle (`$HOME/concat/bin/concat-mcp`);
3. `$PATH/concat`;
4. `/data/data/com.termux/files/usr/bin/concat` (a Termux install);
5. `$HOME/.local/bin/concat`, `$HOME/concat`;
6. `<workspace>/.concat/concat`;
7. `/usr/local/bin/concat`, `/usr/bin/concat` (and each `concat-mcp`).

A manual install still works: build the MCP server
(`cargo build -p concat-mcp` in a Concat checkout, for a Termux/phone
build, or take the official desktop build when driving a PC over SSH)
and place the executable where the list above finds it, at a path the
Antigravity Go process may execute. Note the Android Concat app
(`app.concat.editor`) is a separate app with its own in-process engine;
it does not expose the MCP socket, so the bridge needs the executable
above. Shared-storage paths (`/storage/emulated/0/...`) are not
executable mounts, which is why the binary must live in app-private
storage - media and projects themselves can (and should) live on
shared storage.

### Opening agent projects in the Concat APK

The files are identical (a project is a folder with `project.concat`),
in both directions. The APK's Projects screen lists its own recents
only, so it cannot see a folder the agent created until it is
imported: create projects under `/storage/emulated/0/Concat/<Name>`
(the skill does this by default), then in the APK tap **Import**,
pick that folder (or its parent), and the project is copied in,
registered, and opened.

**Stage media inside the project folder** (`<project>/media/`) before
importing it. Concat references media by absolute path, and the APK
cannot read other apps' shared-storage files by path (scoped
storage), so media left outside the project does not survive the
import copy — the project opens with titles only, pictures and sound
missing. The import copy rewrites media paths to the files copied
inside the project, so a self-contained project opens whole.
Projects left in Antigravity Go's app-private home cannot be read by
the APK at all - keep work products under shared storage.

### Optional config: `$HOME/.gemini/config/concat_mcp.json`

```json
{
  "binary": "/data/data/com.termux/files/usr/bin/concat",
  "roots": ["/storage/emulated/0", "/data/data/com.termux/files/home"],
  "mode": "headless"
}
```

- `binary` - path to the Concat executable (must be executable; a
  configured-but-missing binary disables the bridge rather than
  silently using a different one).
- `roots` - folders Concat may write in headless mode
  (`CONCAT_MCP_ROOTS`). Defaults to shared storage, the agent home and
  the workspace. Projects created from the agent land under these.
- `mode` - `headless` (default; the bridge runs the engine itself),
  `window` (go through an open Concat window's Automation server), or
  `auto`.

## Using it

Ask the agent to edit a video, e.g.:

> Cut /storage/emulated/0/Movies/raw.mp4 into a 30-second vertical short:
> hook title popping in, captions word by word, a warm look on the
> second shot, a dissolve between shots, and export an .mp4.

Or invoke the skill directly: `/concat-video-editing <request>`. The
skill teaches the session shape: `concat_version` → `timeline_read` →
import/place → animate/effects → `preview_frame` to look → save →
`export_start` + `export_wait`, always verifying the finished job
status before claiming success. Times are seconds; keyframe positions
are fractions of a clip; sizes are fractions of the frame - the tool
schemas Concat generates carry the exact ranges.

For a Claude-Code-style client (or the Muse subscription backend's
workspace), the equivalent `.mcp.json` in a workspace is:

```json
{
  "mcpServers": {
    "concat": {
      "command": "/path/to/concat",
      "args": ["--mcp", "headless"],
      "env": { "CONCAT_MCP_ROOTS": "/storage/emulated/0" }
    }
  }
}
```

## SSH Remote Hosts (editing on a PC)

The bridge runs where Antigravity Go runs, so on an SSH turn the tools
above edit this **phone's** projects and are therefore not offered
(SSH turns keep `run_command` against the PC). To edit on the PC
instead, install Concat there and register it with the PC's own
`agy`: add the stdio entry above to the PC's
`~/.gemini/config/mcp_config.json` (or point `concat_mcp.json` at the
PC binary if you ever run the bridge there). The agent on the PC then
spawns `concat --mcp` itself. Alternatively enable Concat's
**Settings → Automation → Scripts and apps** on the PC and use
`--mcp window` so edits go through the open editor instead of a
headless process.

## Troubleshooting

- **No `concat__*` tools in a turn:** no executable binary was
  located. Tap **Install Concat** in Settings → Runtime Setup, check
  the paths above, or set `binary` in `concat_mcp.json`.
  Customizations → MCP Servers shows whether a `concat` entry was
  registered; the Settings card shows the installed version.
- **Tool calls say the subprocess exited / is not executable:** the
  configured binary cannot run under this app on this device
  (wrong architecture, or living on a noexec mount such as shared
  storage). Move it into Termux/app storage and fix the path.
- **A create/save/export is refused as outside the roots:** the
  target folder is not under `CONCAT_MCP_ROOTS`. Add it to `roots`
  in `concat_mcp.json` (folders must already exist).
- **Window mode refusals:** with `mode: "window"`, Concat's window
  must be open with Automation on; otherwise switch to `headless`.
