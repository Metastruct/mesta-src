#!/usr/bin/env python3
"""MCP server for mesta: lets an AI coding agent (Claude Code, opencode, ...) look inside running games.

Talks MCP (JSON-RPC 2.0, one message per line) on stdin/stdout. Finds running clients and servers through the
files the mcp_bridge addon writes to <LOVR save dir>/mesta(-server)/debugport/*.json, and forwards to their debug port
on 127.0.0.1 with the token from that file. Standard library only.

Register it, for example for Claude Code (from the repo root):
    claude mcp add mesta -- python -I tools/mcp/mesta_mcp.py
or see .mcp.json in the repo root. MESTA_SAVE_DIR overrides where the discovery files are looked for.
"""
import base64
import glob
import json
import os
import struct
import sys
import urllib.error
import urllib.request
import zlib

PROTOCOL = '2025-06-18'


def save_dirs():
    """LÖVR save folders of the client (mesta) and the server (mesta-server)."""
    if os.environ.get('MESTA_SAVE_DIR'):
        return [os.environ['MESTA_SAVE_DIR']]
    if sys.platform == 'win32':
        base = os.path.join(os.environ.get('APPDATA', ''), 'LOVR')
    elif sys.platform == 'darwin':
        base = os.path.expanduser('~/Library/Application Support/LOVR')
    else:
        base = os.path.join(os.environ.get('XDG_DATA_HOME', os.path.expanduser('~/.local/share')), 'LOVR')
    return [os.path.join(base, 'mesta'), os.path.join(base, 'mesta-server')]


def recompress_png(data):
    """LÖVR writes PNGs without compression (5-6 MB for a screenshot): recompress the image data."""
    if data[:8] != b'\x89PNG\r\n\x1a\n':
        return data
    chunks, idat, i = [], b'', 8
    while i + 8 <= len(data):
        n, kind = struct.unpack('>I4s', data[i:i + 8])
        body = data[i + 8:i + 8 + n]
        if kind == b'IDAT':
            idat += body
        else:
            chunks.append((kind, body))
        i += 12 + n
    packed = zlib.compress(zlib.decompress(idat), 9)
    out = [data[:8]]
    for kind, body in chunks:
        if kind == b'IEND':
            out.append(struct.pack('>I', len(packed)) + b'IDAT' + packed + struct.pack('>I', zlib.crc32(b'IDAT' + packed)))
        out.append(struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body)))
    return b''.join(out)


def request(game, path, body=None, timeout=10):
    data = json.dumps(body or {}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{game['port']}{path}", data=data, method='POST',
                                 headers={'Authorization': 'Bearer ' + game['token'], 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        try:
            return json.loads(e.read())
        except Exception:
            return {'ok': False, 'error': f'HTTP {e.code}'}


def games():
    """Running games, newest first. Discovery files of games that no longer answer are removed."""
    found = []
    files = [f for d in save_dirs() for f in glob.glob(os.path.join(d, 'debugport', '*.json'))]
    for f in files:
        try:
            with open(f, encoding='utf-8') as fh:
                g = json.load(fh)
            info = request(g, '/info', timeout=1.5)
            if info.get('pid') != g.get('pid'):
                raise OSError('another process answers on that port')
            g['file'] = f
            found.append(g)
        except (OSError, ValueError):
            try:
                os.remove(f)
            except OSError:
                pass
    found.sort(key=lambda g: g.get('started', 0), reverse=True)
    return found


def describe(g):
    return f"{g['role']} {g.get('name') or ''} (pid {g['pid']}, port {g['port']})".replace('  ', ' ')


def pick(target):
    gs = games()
    if not gs:
        raise ToolError('No running game with the mcp_bridge addon found (is debugport 0 set?).')
    target = str(target or 'client').strip()
    for test in (lambda g: str(g['pid']) == target,
                 lambda g: (g.get('name') or '').lower() == target.lower(),
                 lambda g: g['role'] == target):
        match = [g for g in gs if test(g)]
        if match:
            return match[0]
    raise ToolError(f"No game matches '{target}'. Running: " + '; '.join(describe(g) for g in gs))


class ToolError(Exception):
    pass


TARGET = {'type': 'string', 'description': "Which game: 'client' (default, the newest client), 'server', a player/host name, or a pid."}

TOOLS = [
    {'name': 'list_games', 'description': 'List running mesta clients and servers that have the debug port.',
     'inputSchema': {'type': 'object', 'properties': {}}},
    {'name': 'run_lua', 'description': (
        'Run Lua inside a running game and get the returned values as JSON plus anything it printed. '
        'Tries "return <code>" first, so expressions work. Globals: hook, timer, con, weapons, net, SV (server); '
        "require 'client.game' gives the client state (players, pred, weapon, ...)."),
     'inputSchema': {'type': 'object', 'properties': {'code': {'type': 'string'}, 'target': TARGET}, 'required': ['code']}},
    {'name': 'run_command', 'description': 'Run a console command (e.g. "status", "find fog", "sv_cheats 1") and get what it printed.',
     'inputSchema': {'type': 'object', 'properties': {'command': {'type': 'string'}, 'target': TARGET}, 'required': ['command']}},
    {'name': 'screenshot', 'description': 'Take a screenshot of a running client (with the HUD) and return the image.',
     'inputSchema': {'type': 'object', 'properties': {'target': TARGET}}},
    {'name': 'read_log', 'description': "The last lines of a game's console log, optionally only lines containing some text.",
     'inputSchema': {'type': 'object', 'properties': {'target': TARGET, 'lines': {'type': 'integer', 'default': 100},
                                                      'contains': {'type': 'string'}}}},
]


def text(s, error=False):
    return {'content': [{'type': 'text', 'text': s}], 'isError': error}


def call(name, args):
    if name == 'list_games':
        gs = games()
        return text('\n'.join(describe(g) for g in gs) if gs else 'No running games found.')
    if name == 'run_lua':
        g = pick(args.get('target'))
        r = request(g, '/lua', {'code': args['code']})
        out = json.dumps(r.get('results', r.get('error')), indent=1, ensure_ascii=False)
        if r.get('output'):
            out += '\n--- printed ---\n' + r['output']
        return text(out, not r.get('ok'))
    if name == 'run_command':
        g = pick(args.get('target'))
        r = request(g, '/command', {'command': args['command']})
        return text(r.get('output') or r.get('error') or '(no output)', not r.get('ok'))
    if name == 'screenshot':
        g = pick(args.get('target') or 'client')
        if g['role'] != 'client':
            raise ToolError('Screenshots need a client.')
        r = request(g, '/screenshot', timeout=30)
        if not r.get('ok'):
            return text(r.get('error') or 'screenshot failed', True)
        with open(r['path'], 'rb') as fh:
            data = base64.b64encode(recompress_png(fh.read())).decode()
        return {'content': [{'type': 'image', 'data': data, 'mimeType': 'image/png'},
                            {'type': 'text', 'text': r['path']}], 'isError': False}
    if name == 'read_log':
        g = pick(args.get('target'))
        if not g.get('log'):
            raise ToolError('That game has no log file.')
        with open(g['log'], encoding='utf-8', errors='replace') as fh:
            lines = fh.read().splitlines()
        # this run only: from the last "log started" marker
        for i in range(len(lines) - 1, -1, -1):
            if lines[i].startswith('---- log started'):
                lines = lines[i:]
                break
        if args.get('contains'):
            lines = [l for l in lines if args['contains'] in l]
        return text('\n'.join(lines[-int(args.get('lines') or 100):]) or '(empty)')
    raise ToolError(f'Unknown tool {name}')


def handle(msg):
    method, mid = msg.get('method'), msg.get('id')
    if method == 'initialize':
        version = (msg.get('params') or {}).get('protocolVersion') or PROTOCOL
        return {'protocolVersion': version, 'capabilities': {'tools': {}},
                'serverInfo': {'name': 'mesta', 'version': '1'}}
    if method == 'ping':
        return {}
    if method == 'tools/list':
        return {'tools': TOOLS}
    if method == 'tools/call':
        p = msg.get('params') or {}
        try:
            return call(p.get('name'), p.get('arguments') or {})
        except ToolError as e:
            return text(str(e), True)
        except (OSError, ValueError, KeyError) as e:
            return text(f'{type(e).__name__}: {e}', True)
    if mid is not None:
        raise LookupError(method)
    return None


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if 'method' not in msg:
            continue  # a response to something we never send
        try:
            result = handle(msg)
            reply = None if 'id' not in msg else {'jsonrpc': '2.0', 'id': msg['id'], 'result': result}
        except LookupError as e:
            reply = {'jsonrpc': '2.0', 'id': msg['id'], 'error': {'code': -32601, 'message': f'Method not found: {e}'}}
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + '\n')
            sys.stdout.flush()


if __name__ == '__main__':
    main()
