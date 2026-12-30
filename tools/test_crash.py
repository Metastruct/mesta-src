#!/usr/bin/env python3
"""Crashes a headless server and a desktop client in every way of game/lib/crashtest.lua and checks the reports.

usage: python3 -I tools/test_crash.py [server|client|together|web] ...   (default: all; web needs cefoff beside the engine)
LOVR names the engine (default build/bin/lovr). Needs tools/build_crash.sh. The client opens a window for some seconds.
Save folders and output go to build/crash/, not to the player's; ports are free ones on this machine. Only processes
started here are stopped.
"""
import http.server, os, re, resource, shutil, signal, socket, subprocess, sys, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOVR = os.environ.get('LOVR', ROOT + '/build/bin/lovr')
WORK = ROOT + '/build/crash'
SECRET = 'hunter2-Geheimnis'
failed = 0


def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


class Game:
    def __init__(self, role, *args, data='data', env=None):
        self.role, self.port = role, None
        self.data = f'{WORK}/{data}'
        self.folder = f'{self.data}/LOVR/{"mesta-server" if role == "server" else "mesta"}/crashes'
        self.out_path = f'{WORK}/{role}.out'
        os.makedirs(self.data, exist_ok=True)
        command = [LOVR, ROOT + '/game', '+debugport', '0']
        if role == 'server':
            self.port = free_port(socket.SOCK_DGRAM)
            command += ['--server', '+sv_port', str(self.port), '+sv_http_port', str(free_port(socket.SOCK_STREAM))]
        else:
            command += ['--noconfig', '+volume', '0', '+cl_autoconnect', '0', '+name', 'crashtest']
        self.out = open(self.out_path, 'wb')
        self.log = f'{ROOT}/logs/{"server" if role == "server" else "client.crashtest"}.console.log'
        self.log_start = os.path.getsize(self.log) if os.path.exists(self.log) else 0
        # 1: no core dump, not even through a pipe to systemd-coredump
        self.process = subprocess.Popen(command + list(args), stdin=subprocess.PIPE, stdout=self.out, stderr=self.out,
            env={**os.environ, 'XDG_DATA_HOME': self.data, 'MESTA_CRASH_SECRET': SECRET, **(env or {})},
            preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_CORE, (1, 1)))

    def text(self):
        """Its output and what it added to its log: into a file, the client writes its output only in big pieces."""
        text = open(self.out_path, errors='replace').read()
        if os.path.exists(self.log):
            with open(self.log, 'rb') as f:
                f.seek(self.log_start)
                text += f.read().decode(errors='replace')
        return text

    def wait_for(self, text, seconds=40):
        end = time.time() + seconds
        while time.time() < end:
            if text in self.text():
                return True
            if self.process.poll() is not None:
                return text in self.text()
            time.sleep(0.05)
        return False

    def ready(self):
        return self.wait_for('type "help"' if self.role == 'server' else 'mesta client - lovr')

    def say(self, line):
        self.process.stdin.write(line.encode() + b'\n')
        self.process.stdin.flush()

    def end(self, seconds=40):
        # without this a server that wants to exit waits for its thread that reads the console, with or without the library
        self.process.stdin.close()
        try:
            return self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            return 'did not end'


def reports(folder, kind):
    return sorted(f for f in (os.listdir(folder) if os.path.isdir(folder) else []) if f.startswith(kind))


def check(name, problems, *files):
    global failed
    for f in files:
        if os.path.exists(f) and SECRET in open(f, errors='replace').read():
            problems.append(f'the secret is in {f}')
    failed += bool(problems)
    print(('FAIL ' if problems else 'ok   ') + name + ''.join('\n       ' + p for p in problems), flush=True)


CASES = {  # kind: signal, what the report has to match; {x+n}: n lines below the start of kinds.x
    'null': (signal.SIGSEGV, ['address  0x10, writing', r'lib/crashtest\.lua:{null+2}, function of line {null}',
        r'password = string of 17 bytes, chat = "literal"', r'(shared/convar|lib/timer)\.lua:\d+, function of line \d+']),
    'loop': (signal.SIGSEGV, ['address  0x40, writing', 'running: compiled code', r'began at lib/crashtest\.lua:{loop+3}',
        r'\*  lib/crashtest\.lua:{loop+\d}', 'function of line {loop}']),
    'call': (signal.SIGSEGV, [r'#0 .*mesta_crash_test_later\+', 'running: compiled code', r'\*  lib/crashtest\.lua:{call+\d}',
        'function of line {call}']),
    'abort': (signal.SIGABRT, ['SIGABRT', 'sent by  process .*this one', r'lib/crashtest\.lua:{abort+2}, function of line {abort}']),
    'overflow': (signal.SIGSEGV, ['stack overflow', r'mesta_crash_test_overflow\S*\+',
        r'lib/crashtest\.lua:{overflow+1}, function of line {overflow}']),
    'thread': (signal.SIGSEGV, ['address  0x20, writing', 'one with Lua', r'state thread crashtest\.lua:\d+ \S+ of thread',
        r'lib/crashtest\.lua:{thread+1} thread:3, function of line 2', r'lib/crashtest\.lua:{thread+1} thread:6', 'value = 32',
        'another thread than the one that crashed']),
    'hook': (signal.SIGSEGV, ['owner    crash_test_owner', 'event    CrashTestEvent', r'lib/crashtest\.lua:{null+2}, function of line {null}',
        r'Lua error: hook CrashTestEvent/crash_test_broken, lib/crashtest\.lua:\d+', r'addon: addons/\S+\.lua']),
}


def pattern(p):
    lines = open(ROOT + '/game/lib/crashtest.lua').read().split('\n')

    def line(m):
        n = 1 + next(i for i, l in enumerate(lines) if l.startswith(f'function kinds.{m[1]}('))
        if m[2] == r'+\d':
            return '(' + '|'.join(str(n + k) for k in range(10)) + r')\b'
        return str(n + int(m[2] or 0))
    return re.sub(r'\{(\w+)(\+\d+|\+\\d)?\}', line, p)


def crashes(role):
    shutil.rmtree(f'{WORK}/data', ignore_errors=True)
    for kind, (sig, want) in CASES.items():
        # the server while it runs, by its console; the client by its command line, two seconds after the start
        g = Game(role, '--crash-test', *([] if role == 'server' else ['+crash_test', kind, '2']))
        problems = [] if g.ready() else ['did not start']
        if role == 'server':
            g.say('crash_test ' + kind)
        status = g.end()
        if status != -sig:
            problems.append(f'ended with {status}, not by signal {int(sig)}')
        said = re.search(r'mesta: crash report: (\S+)', g.text())
        report = open(said[1]).read() if said else ''
        if not said:
            problems.append('no report was announced')
        for p in want + ['== registers ==', f'mesta {role}, build', 'end of the report']:
            if not re.search(pattern(p), report):
                problems.append(f'not in the report: {pattern(p)}')
        if 'broke off' in report:
            problems.append('a section broke off')
        check(f'{role} {kind}', problems, *([said[1]] if said else []))

    # the next start says so, once
    found = []
    for _ in range(2):
        g = Game(role)
        g.ready()
        g.process.terminate()
        g.end()
        found.append(re.search(r'the last run crashed \(SIGSEGV, .*report: (\S+)', g.text()))
    ok = found[0] and os.path.exists(found[0][1]) and not found[1]
    check(f'{role}: the next start names the report, once', [] if ok else [str(found)])

    # an ordinary Lua error, a report on demand from outside and by command, and the game without the library
    g = Game(role, '--crash-test', *([] if role == 'server' else ['+crash_test', 'error', '2']))
    g.ready()
    before = len(reports(g.folder, 'crash-'))
    if role == 'server':
        g.say('crash_test error')
    status = g.end()
    problems = [] if status == 1 else [f'ended with {status}, not 1']
    if len(reports(g.folder, 'crash-')) != before:
        problems.append('a crash report for a Lua error')
    if not re.search(r'Error:\s+.*lib/crashtest\.lua:\d+: crash_test: a Lua error on purpose', g.text()):
        problems.append('the error was not printed')
    check(f'{role}: a Lua error ends the game as before', problems)

    g = Game(role, '+cl_autoquit', '9') if role == 'client' else Game(role)
    g.ready()
    problems = []
    for n in range(1, 4):
        time.sleep(1.2)
        g.process.send_signal(signal.SIGUSR2)
        end = time.time() + 5
        while time.time() < end and g.text().count('mesta: report: ') < n:
            time.sleep(0.05)
        if g.text().count('mesta: report: ') < n:
            problems.append(f'SIGUSR2 number {n} wrote no report')
    if role == 'server':
        time.sleep(1.2)
        g.say('crash_report')
        if not g.wait_for('] report: /', 5):
            problems.append('the command crash_report wrote no report')
        g.say('echo still here')
        if not g.wait_for('still here', 5):
            problems.append('the server does not answer any more')
        g.say('quit')
    status = g.end()
    if status != 0:
        problems.append(f'ended with {status}, not 0')
    files = [f'{g.folder}/{f}' for f in reports(g.folder, 'report-')]
    if not files or any('end of the report' not in open(f).read() or 'Lua stack' not in open(f).read() for f in files):
        problems.append('a report is not complete')
    check(f'{role}: reports on demand, and the game goes on', problems, *files)

    g = Game(role, '--crash-test', *([] if role == 'server' else ['+cl_autoquit', '3']), env={'MESTA_CRASH_LIB': ''})
    problems = [] if g.ready() else ['did not start']
    if role == 'server':
        g.say('crash_test null')
        if not g.wait_for('Unknown command "crash_test"', 5):
            problems.append('crash_test exists')
        g.say('quit')
    status = g.end()
    if status != 0:
        problems.append(f'ended with {status}')
    check(f'{role}: runs without the library', problems)


def together():
    """A client on a server, with a password and chat: what is going on shows, what is secret does not."""
    server = Game('server', '+rcon_password', SECRET, data='data-together')
    problems = [] if server.ready() else ['the server did not start']
    client = Game('client', '+rcon_password', SECRET, '+connect', f'127.0.0.1:{server.port}', '+cl_autoquit', '25',
        data='data-together')
    if not server.wait_for('crashtest'):
        problems.append('the client did not join')
    time.sleep(2)
    server.say(f'say {SECRET}')
    time.sleep(0.5)
    for g in (server, client):
        g.process.send_signal(signal.SIGUSR2)
        if not g.wait_for('mesta: report: ', 5):
            problems.append(f'no report of the {g.role}')
    time.sleep(1.5)
    server.say('say after the report')
    if not client.wait_for('after the report', 5):
        problems.append('the client does not hear the server any more')
    client.process.send_signal(signal.SIGSEGV)
    if client.end() != -signal.SIGSEGV:
        problems.append('the client did not crash')
    server.say('quit')
    if server.end() != 0:
        problems.append('the server did not end well')
    files = [f'{g.folder}/{f}' for g in (server, client) for k in ('report-', 'crash-') for f in reports(g.folder, k)]
    text = ''.join(open(f).read() for f in files if '/mesta/' in f)
    if not re.search(r' net: \w+', text):
        problems.append('no net message among the breadcrumbs of the client')
    if SECRET not in client.text():
        problems.append('the client did not get the chat line: this test proves nothing')
    check('client and server together, no secrets in the reports', problems, *files)


def children(pid):
    """The processes below this one."""
    out = subprocess.run(['ps', '-eo', 'pid=,ppid='], capture_output=True, text=True).stdout
    parents = [tuple(map(int, line.split())) for line in out.splitlines()]
    found, new = set(), {pid}
    while new:
        new = {p for p, parent in parents if parent in new} - found
        found |= new
    return found


def web():
    """A client that crashes while a web page is on: the report is written and the browser goes too."""
    if not os.path.isdir(os.path.dirname(LOVR) + '/cefoff'):
        return print('skip web: no cefoff beside the engine')
    beats = []

    class Page(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            beats.append(self.path)
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.end_headers()
            self.wfile.write(b'<title>t</title><script>setInterval(()=>fetch("/beat"+Date.now()),200)</script>')

        def log_message(self, *_):
            pass

    site = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Page)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    server = Game('server', data='data-web')
    problems = [] if server.ready() else ['the server did not start']
    client = Game('client', '+connect', f'127.0.0.1:{server.port}', '+cl_autoquit', '60', '--crash-test',
        '+crash_test', 'web', '8', data='data-web', env={'MESTA_CRASH_WEB': f'127.0.0.1:{site.server_port}'})
    if not server.wait_for('crashtest'):
        problems.append('the client did not join')
    end = time.time() + 20
    while time.time() < end and len(beats) < 10:
        time.sleep(0.1)
    if len(beats) < 10:
        problems.append(f'the page does not run ({len(beats)} requests): this test proves nothing')
    browser = children(client.process.pid)
    client.process.send_signal(signal.SIGUSR2)
    if not client.wait_for('mesta: report: ', 5):
        problems.append('no report on demand')
    before = len(beats)
    time.sleep(2)
    if len(beats) - before < 4:
        problems.append('the page stopped after a report on demand')
    client.process.send_signal(signal.SIGSEGV)
    if client.end() != -signal.SIGSEGV:
        problems.append('the client did not crash')
    files = [f'{client.folder}/{f}' for f in reports(client.folder, 'crash-')]
    if not files or 'end of the report' not in open(files[-1]).read():
        problems.append('no complete crash report')
    end = time.time() + 10
    while time.time() < end and (left := [p for p in browser if os.path.exists(f'/proc/{p}')]):
        time.sleep(0.2)
    if not browser:
        problems.append('no process of the browser was seen')
    if left:
        problems.append(f'processes of the browser stayed: {left}')
    server.say('quit')
    server.end()
    check(f'client with a web page ({len(browser)} processes of the browser)', problems, *files)


def main():
    what = sys.argv[1:] or ['server', 'client', 'together', 'web']
    for w in what:
        if w in ('together', 'web'):
            globals()[w]()
        else:
            crashes(w)
    print(f'{failed} FAILED' if failed else 'all passed')
    return failed != 0


sys.exit(main())
