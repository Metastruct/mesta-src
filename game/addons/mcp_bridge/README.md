# MCP bridge

Lets AI coding agents (Claude Code, opencode, ...) look inside running mesta clients and servers on your own
machine, so they can check game state directly instead of relying on screenshots and logs.

Two parts:

- this addon: a small debug port in every client and server, on 127.0.0.1 only (the first free TCP port
  from 27040, `debugport_port`). It writes `debugport/<role>-<pid>.json` (port and a random token) to the
  game's save folder (`%APPDATA%\LOVR\mesta`, the server's in `mesta-server`), and every request needs that token.
  Requests from browsers (with an Origin header) are refused.
- `tools/mcp/mesta_mcp.py`: an MCP server (Python, standard library only) that finds those files and forwards
  tool calls. `.mcp.json` in the repo root registers it for Claude Code.

| Tool | What it does |
| --- | --- |
| `list_games` | running clients and servers |
| `run_lua` | runs Lua, returns the values as JSON plus anything printed (`target`: `client` (default), `server`, a name or a pid) |
| `run_command` | runs a console command and returns what it printed |
| `screenshot` | saves the next client frame with the HUD and returns the image |
| `read_log` | the last lines of the game's console log (this run), optionally only lines containing some text |

`+debugport 0` on the command line (or `debugport 0` in `autoexec.cfg`) turns the port off. Deleting this
folder removes it; the game doesn't depend on it.

**Security**: whoever can read your save folder can run any Lua in your game, the same as anyone who can
edit your game files. The port never listens beyond 127.0.0.1.
