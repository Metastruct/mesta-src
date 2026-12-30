/* Tests crash.c without the game: every case runs in a process of its own that crashes, and the report is checked.
   crash-test.sh (Godot) or tools/build_crash.sh --test (LÖVR) builds and runs it; `crash-test FOLDER case` runs one, `crash-test FOLDER` all. */
#define _GNU_SOURCE
#include "crash.h"
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
#include "lj_obj.h"
#include "lj_bc.h"
#include "lj_frame.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define KEEP __attribute__((noinline, noclone, used))

static char folder[512];

KEEP int native_boom(int *p) { return *p + 1; }
KEEP int native_ok(int i) { return i + 1; }
KEEP int maybe_boom(int i) { volatile int r = i < 5000 ? i : native_boom((int *)(long)16); return r; }
#pragma GCC diagnostic ignored "-Winfinite-recursion"
KEEP int overflow(volatile char *up) { volatile char a[512]; a[0] = *up; return overflow(a) + a[0]; }
KEEP int divide(int a, int b) { return a / b; }
KEEP void trap(void) { __asm__ volatile("ud2"); }

static int l_boom(lua_State *L) { lua_pushinteger(L, native_boom((int *)lua_tointeger(L, 1))); return 1; }
static int l_overflow(lua_State *L) { char c = 1; lua_pushinteger(L, overflow(&c)); return 1; }
static int l_abort(lua_State *L) { (void)L; abort(); }
static int l_trap(lua_State *L) { (void)L; trap(); return 0; }
static int l_divide(lua_State *L) { lua_pushinteger(L, divide(1, (int)lua_tointeger(L, 1))); return 1; }
static int l_nowhere(lua_State *L) { void (*volatile f)(void) = (void (*)(void))lua_tointeger(L, 1); f(); return 0; }
static int l_kill(lua_State *L) { kill(getpid(), (int)lua_tointeger(L, 1)); return 0; }
static int l_report(lua_State *L)
{
	const char *p = crash_report(luaL_checkstring(L, 1));
	if (p) lua_pushstring(L, p); else lua_pushnil(L);
	return 1;
}
static void *thread_main(void *arg) { (void)arg; crash_thread(); return (void *)(long)native_boom((int *)32); }
static int l_thread(lua_State *L)
{
	pthread_t t;
	(void)L;
	pthread_create(&t, NULL, thread_main, NULL);
	pthread_join(t, NULL);
	return 0;
}
/* A thread with a Lua state of its own. */
static void *worker_main(void *arg)
{
	lua_State *L = luaL_newstate();
	luaL_openlibs(L);
	lua_pushcfunction(L, l_boom);
	lua_setglobal(L, "boom");
	crash_thread();
	crash_add_state(L, "worker");
	if (luaL_loadbuffer(L, arg, strlen(arg), "@worker.lua") || lua_pcall(L, 0, 0, 0)) printf("LUA ERROR: %s\n", lua_tostring(L, -1));
	crash_remove_state(L);
	lua_close(L);
	crash_thread_end();
	return NULL;
}
static int l_worker(lua_State *L)
{
	pthread_t t;
	pthread_create(&t, NULL, worker_main, (void *)luaL_checkstring(L, 1));
	pthread_join(t, NULL);
	return 0;
}
/* Calls a Lua function from C, as the extension does. */
static int l_call(lua_State *L) { lua_call(L, lua_gettop(L) - 1, 0); return 0; }

/* Handlers of others. */
static void godot_like(int sig)
{
	(void)!write(1, "OLD HANDLER\n", 12);
	signal(sig, SIG_DFL);
}
static void (*ours)(int, siginfo_t *, void *);
static void calls_back(int sig, siginfo_t *i, void *u) { (void)!write(1, "TOP HANDLER\n", 12); ours(sig, i, u); }
static int my_filter(int sig, siginfo_t *i, void *u)
{
	ucontext_t *c = u;
	(void)i;
	if (sig != SIGILL) return 0;
	c->uc_mcontext.gregs[REG_RIP] += 2;	/* over the ud2 */
	return 1;
}
static int hangs(void *user, crash_state *out, int max) { (void)user; (void)out; (void)max; for (;;) {} return 0; }
static int from_table(void *user, crash_state *out, int max)
{
	(void)max;
	out[0].L = user;
	out[0].realm = "from-table";
	return 1;
}

typedef struct {
	const char *name;
	int signal;		/* how the process has to end; 0: normally */
	const char *lua;
	const char *want[12];
} test;

static const test tests[] = {
	{ "c_function", SIGSEGV,
		"local function inner(a, ...)\n\tlocal text = 'hello'\n\tboom(a)\n\treturn text\nend\n"
		"local t = { go = function(x)\n\tinner(x, 1, 2)\nend }\nt.go(16)\n",
		{ "SIGSEGV", "address  0x10, reading (a null pointer", "native_boom+", "l_boom+", "case.lua:3, function of line 1, calling boom",
			"a = 16, text = \"hello\"", "case.lua:7, function of line 6", "case.lua:9, function of line 0, calling .go",
			"owner    addon:test", "event    Think", "load: something", "end of the report" } },
	{ "in_trace", SIGSEGV,	/* the machine code itself faults */
		"local ffi = require 'ffi'\nlocal buf, box = ffi.new('int[8]'), ffi.new('int *[1]')\nbox[0] = buf\n"
		"local function store(q, i)\n\tq[0][0] = i\nend\nlocal function hot(q)\n\tfor i = 1, 1e6 do\n\t\tstore(q, i)\n"
		"\t\tif i == 5000 then q[0] = ffi.cast('int *', 64) end\n\tend\nend\nhot(box)\n",
		{ "SIGSEGV", "address  0x40, writing", "(generated code)", "in compiled code: trace", "the last known place before",
			"case.lua", "function of line 7", "case.lua:13", "end of the report" } },
	{ "ffi_in_trace", SIGSEGV,	/* C called by a trace, from a function compiled into it */
		"local ffi = require 'ffi'\nlocal f = ffi.cast('int (*)(int)', MAYBE)\nlocal n = 0\n"
		"local function one(i)\n\tn = n + f(i)\nend\nlocal function hot()\n\tfor i = 1, 1e6 do\n\t\tone(i)\n\tend\nend\nhot()\n",
		{ "native_boom+", "maybe_boom+", "(generated code)", "in compiled code: trace", ", loop, began at case.lua:",
			"contains: case.lua:4", "case.lua:9, function of line 7", "case.lua:12", "end of the report" } },
	{ "inlined", SIGSEGV,	/* with a snapshot within the function */
		"local ffi = require 'ffi'\nlocal f = ffi.cast('int (*)(int)', MAYBE)\nlocal t = {}\n"
		"local function one(i)\n\tt[i] = i\n\tt[i + 1] = f(i)\n\tt.x = i\nend\n"
		"local function hot()\n\tfor i = 1, 1e6 do\n\t\tone(i)\n\tend\nend\nhot()\n",
		{ "native_boom+", "in compiled code: trace", "*  case.lua:6, function of line 4, compiled into the trace", "*  case.lua:11",
			"case.lua:11, function of line 9", "case.lua:14", "end of the report" } },
	{ "coroutine", SIGSEGV,
		"local co = coroutine.wrap(function(v)\n\tcoroutine.yield(1)\n\tboom(8)\nend)\nco(1)\nco(2)\n",
		{ "case.lua:3, function of line 1", "that was coroutine", "case.lua:6", "end of the report" } },
	{ "nested", SIGSEGV,	/* Lua, C, Lua, pcall, metamethod */
		"local m = setmetatable({}, { __index = function(t, k)\n\tboom(8)\nend })\n"
		"call(function()\n\tpcall(function()\n\t\tlocal x = m.foo\n\t\treturn x\n\tend)\nend)\n",
		{ "case.lua:2, function of line 1", "case.lua:6, function of line 5", "case.lua:5, function of line 4", "l_call",
			"case.lua:4, function of line 0", "end of the report" } },
	{ "overflow", SIGSEGV, "overflow()\n", { "stack overflow", "overflow+", "case.lua:1", "end of the report" } },
	{ "abort", SIGABRT, "abort()\n", { "SIGABRT", "sent by", "l_abort", "case.lua:1", "end of the report" } },
	{ "trap", SIGILL, "trap()\n", { "SIGILL", "trap+", "case.lua:1", "end of the report" } },
	{ "divide", SIGFPE, "divide(0)\n", { "SIGFPE", "divide+", "case.lua:1", "end of the report" } },
	{ "nowhere", SIGSEGV, "nowhere(0)\n", { "jumped there", "(no code there)", "l_nowhere+", "case.lua:1", "end of the report" } },
	{ "thread", SIGSEGV, "thread()\n", { "one without Lua", "native_boom+", "thread_main+", "another thread than",
			"case.lua:1", "end of the report" } },
	{ "own_state", SIGSEGV,	/* the second thread crashes in a Lua state of its own, the first one has ended well */
		"worker('local a = 1')\nworker('local function f(n)\\n\\tboom(n)\\nend\\nf(24)')\n",
		{ "one with Lua", "state worker", "worker.lua:2, function of line 1, calling boom", "n = 24", "worker.lua:4",
			"state server", "another thread than", "case.lua:2", "end of the report" } },
	{ "hidden", SIGSEGV,
		"local function f(password)\n\tlocal mode = 'literal'\n\tboom(8)\n\treturn mode\nend\n"
		"loadstring('local f, chat = ... f(\"se\" .. \"cret\") return chat', nil)(f, 'sec' .. 'ret talk')\n",
		{ "password = string of 6 bytes, mode = \"literal\"", "chat = string of 11 bytes", "[string]:1", "event    Think",
			"end of the report" } },
	{ "sent", SIGSEGV, "kill(11)\n", { "sent by", "(this one)", "case.lua:1", "end of the report" } },
	{ "gc", SIGSEGV, "do local u = newproxy(true)\ngetmetatable(u).__gc = function() boom(8) end end\ncollectgarbage()\n",
		{ "case.lua:2", "case.lua:3", "end of the report" } },
	{ "old_handler", SIGSEGV, "boom(8)\n", { "native_boom+", "end of the report" } },
	{ "top_handler", SIGSEGV, "boom(8)\n", { "native_boom+", "end of the report" } },
	{ "top_abort", SIGABRT, "abort()\n", { "SIGABRT", "end of the report" } },
	{ "broken_state", SIGSEGV, "smash()\nboom(8)\n", { "native_boom+", "a broken link", "end of the report" } },
	{ "dead_state", SIGSEGV, "boom(8)\n", { "not a Lua state", "native_boom+", "end of the report" } },
	{ "hanging", SIGSEGV, "boom(8)\n", { "native_boom+", "broke off: it took too long", "registers", "end of the report" } },
	{ "table", SIGSEGV, "boom(8)\n", { "state from-table", "case.lua:1", "end of the report" } },
	{ "report", 0, "local function f()\n\tlocal p = report('just asking')\n\tassert(p)\n\tassert(report('again') == nil)\nend\nf()\n",
		{ "SIGUSR2", "reason   just asking", "l_report", "case.lua:2, function of line 1", "end of the report" } },
	{ "usr2_hot", 0,	/* from outside, while a compiled loop runs; it has to end with the right sum */
		"local ffi = require 'ffi'\nlocal f = ffi.cast('int (*)(int)', OK)\nlocal n = 0\n"
		"local t = os.clock()\nwhile os.clock() - t < 1 do\n\tfor i = 1, 1000000 do\n\t\tn = n + f(i) - i\n\tend\nend\n"
		"assert(n % 1000000 == 0)\n",
		{ "SIGUSR2", "case.lua:", "end of the report" } },
	{ "storm", SIGSEGV,	/* a signal at any time, in the middle of recording, collecting, leaving traces ...; run 200 times */
		"local ffi = require 'ffi'\nlocal f = ffi.cast('int (*)(int)', OK)\nlocal keep = {}\n"
		"local mt = { __index = function(t, k) return k end }\n"
		"while true do\n\tlocal g = loadstring('local f, t = ... local n = 0 for i = 1, 300 do if i % 7 == 0 then n = n + f(i) else n = n + #t[i] end end return n')\n"
		"\tlocal t = setmetatable({}, mt)\n\tfor i = 1, 300 do t[i] = tostring(i) .. 'x' end\n\tkeep[#keep % 50 + 1] = t\n"
		"\tlocal co = coroutine.wrap(function(...) local a = coroutine.yield(1) return pcall(g, f, t) end)\n\tco() co()\nend\n",
		{ "sent by", "Lua stack", "case.lua:", "end of the report" } },
	{ "filter", 0, "trap()\n", { NULL } },
	{ "uninstall", SIGSEGV, "boom(8)\n", { NULL } },
	{ NULL, 0, NULL, { NULL } }
};

static int l_smash(lua_State *L)
{
	/* A wrong link below the function that called us: the walk must end there, not fault. */
	TValue *frame = L->base - 1;
	if (frame_islua(frame)) frame_prevl(frame)->ftsz = 0x4141414141414140;
	return 0;
}

static int run_one(const test *t)
{
	static const luaL_Reg lib[] = { { "boom", l_boom }, { "overflow", l_overflow }, { "abort", l_abort }, { "trap", l_trap },
		{ "divide", l_divide }, { "nowhere", l_nowhere }, { "kill", l_kill }, { "report", l_report }, { "thread", l_thread }, { "worker", l_worker },
		{ "call", l_call }, { NULL, NULL } };
	struct rlimit core = { 1, 1 };	/* 1: no core dump, not even through a pipe to systemd-coredump */
	const luaL_Reg *r;
	lua_State *L = luaL_newstate();
	int i;
	if (!getenv("CRASH_TEST_CORE")) setrlimit(RLIMIT_CORE, &core);
	luaL_openlibs(L);
	for (r = lib; r->name; r++) { lua_pushcfunction(L, r->func); lua_setglobal(L, r->name); }
	lua_pushcfunction(L, l_smash);
	lua_setglobal(L, "smash");
	lua_pushinteger(L, (lua_Integer)maybe_boom); lua_setglobal(L, "MAYBE");
	lua_pushinteger(L, (lua_Integer)native_ok); lua_setglobal(L, "OK");

	if (!strcmp(t->name, "old_handler")) signal(SIGSEGV, godot_like);
	if (!crash_set_folder(folder, 5)) { perror(folder); return 3; }
	crash_set_versions("crash-test 1");
	if (!crash_install()) { perror("crash_install"); return 3; }
	if (!strcmp(t->name, "top_handler") || !strcmp(t->name, "top_abort")) {
		struct sigaction a, old;
		int sig = t->signal;
		sigaction(sig, NULL, &old);
		ours = old.sa_sigaction;
		memset(&a, 0, sizeof(a));
		a.sa_sigaction = calls_back;
		a.sa_flags = SA_SIGINFO | SA_ONSTACK;
		sigaction(sig, &a, NULL);
		crash_install();	/* again on top: a ring of handlers now */
	}
	if (!strcmp(t->name, "hanging")) { crash_lua h = { hangs, NULL }; crash_set_lua(&h); }
	else if (!strcmp(t->name, "table")) { crash_lua h = { from_table, L }; crash_set_lua(&h); }
	else if (!strcmp(t->name, "dead_state")) { crash_add_state((lua_State *)folder, "gone"); crash_add_state((lua_State *)8, "bad"); }
	else crash_add_state(L, "server");
	if (!strcmp(t->name, "filter")) crash_set_filter(my_filter);
	if (!strcmp(t->name, "uninstall")) crash_uninstall();
	for (i = 0; i < 100; i++) crash_note("tick", "x");
	crash_note("load", "something");
	crash_now(CRASH_OWNER, "addon:test");
	crash_now(CRASH_EVENT, "Think");
	if (!strcmp(t->name, "hidden")) {	/* and the numbered texts */
		crash_hide_strings(1);
		crash_now(CRASH_EVENT, "");
		crash_now_labels()[CRASH_EVENT] = crash_label("Think");
	}
	if (!strcmp(t->name, "usr2_hot")) {
		pid_t parent = getpid();
		if (!fork()) { usleep(400000); kill(parent, SIGUSR2); _exit(0); }
	}
	if (!strcmp(t->name, "storm")) {
		pid_t parent = getpid();
		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		if (!fork()) { usleep(500 + (unsigned)now.tv_nsec / 7 % 30000); kill(parent, SIGSEGV); _exit(0); }
	}
	if (luaL_loadbuffer(L, t->lua, strlen(t->lua), "@case.lua") || lua_pcall(L, 0, 0, 0)) {
		printf("LUA ERROR: %s\n", lua_tostring(L, -1));
		return 2;
	}
	crash_remove_state(L);
	lua_close(L);
	crash_uninstall();
	return 0;
}

static char *slurp(const char *path)
{
	FILE *f = fopen(path, "r");
	char *s = calloc(1, 1 << 20);
	if (f) { if (!fread(s, 1, (1 << 20) - 1, f)) s[0] = 0; fclose(f); }
	return s;
}

static int quiet;

static int check(const char *self, const test *t, int show)
{
	char latest[600], out[600], command[1300], *report, *output;
	int status, i, bad = 0;
	pid_t pid;
	snprintf(latest, sizeof(latest), "%s/latest.txt", folder);
	snprintf(out, sizeof(out), "%s/output", folder);
	unlink(latest);
	(void)command;
	if (!(pid = fork())) {
		int fd = open(out, O_WRONLY | O_CREAT | O_TRUNC, 0600);
		dup2(fd, 1);
		dup2(fd, 2);
		setenv("CRASH_TEST_CHILD", "1", 1);
		execl(self, self, folder, t->name, (char *)NULL);
		_exit(9);
	}
	waitpid(pid, &status, 0);
	report = slurp(latest);
	output = slurp(out);
	if (t->signal ? !(WIFSIGNALED(status) && WTERMSIG(status) == t->signal) : status != 0) {
		printf("  ended with status 0x%x, wanted signal %d\n", status, t->signal);
		bad = 1;
	}
	for (i = 0; i < 12 && t->want[i]; i++) if (!strstr(report, t->want[i])) { printf("  missing: %s\n", t->want[i]); bad = 1; }
	if (!t->want[0] && report[0]) { printf("  a report that should not be there\n"); bad = 1; }
	if (!strcmp(t->name, "old_handler") && !strstr(output, "OLD HANDLER")) { printf("  the old handler was not called\n"); bad = 1; }
	if (!strncmp(t->name, "top_", 4) && !strstr(output, "TOP HANDLER")) { printf("  the top handler was not called\n"); bad = 1; }
	if (!strcmp(t->name, "hidden") && strstr(report, "secret")) { printf("  a secret is in the report\n"); bad = 1; }
	/* In the storm the unwinder may fail: LuaJIT's assembler parts do not describe their stack at each instruction. */
	if (strcmp(t->name, "storm") && strstr(report, "broke off: signal")) { printf("  a section crashed\n"); bad = 1; }
	if (bad || !quiet) printf("%s %s\n", bad ? "FAIL" : "ok  ", t->name);
	if (bad || show) printf("%s\n%s\n", output, report);
	free(report);
	free(output);
	return bad;
}

static int count_reports(void)
{
	DIR *d = opendir(folder);
	struct dirent *e;
	int n = 0;
	while (d && (e = readdir(d))) n += !strncmp(e->d_name, "crash-", 6);
	if (d) closedir(d);
	return n;
}

int main(int argc, char **argv)
{
	const test *t;
	int bad = 0, i;
	if (argc < 2 || argv[1][0] != '/') { printf("crash-test /ABSOLUTE/FOLDER [case]\n"); return 1; }
	snprintf(folder, sizeof(folder), "%s", argv[1]);
	if (argc > 2) {
		for (t = tests; t->name; t++) if (!strcmp(t->name, argv[2]))
			return getenv("CRASH_TEST_CHILD") ? run_one(t) : check("/proc/self/exe", t, 1);
		return 1;
	}
	crash_set_folder(folder, 5);
	for (t = tests; t->name; t++) {
		int left = strcmp(t->name, "storm") ? 1 : 200;
		quiet = left > 1;
		while (left-- && !check("/proc/self/exe", t, 0)) {}
		quiet = 0;
		if (left >= 0) bad++; else if (!strcmp(t->name, "storm")) printf("ok   storm, 200 times\n");
	}
	crash_set_folder(folder, 5);
	i = count_reports();
	printf("%s only 5 crash reports stay (%d)\n", i == 5 ? "ok  " : "FAIL", i);
	bad += i != 5;
	{	/* the price of a breadcrumb */
		struct timespec a, b;
		clock_gettime(CLOCK_MONOTONIC, &a);
		for (i = 0; i < 1000000; i++) crash_now(CRASH_EVENT, "PlayerTick");
		clock_gettime(CLOCK_MONOTONIC, &b);
		printf("crash_now  %.1f ns\n", ((double)(b.tv_sec - a.tv_sec) * 1e9 + (double)(b.tv_nsec - a.tv_nsec)) / 1e6);
		clock_gettime(CLOCK_MONOTONIC, &a);
		for (i = 0; i < 1000000; i++) crash_note("event", "PlayerTick");
		clock_gettime(CLOCK_MONOTONIC, &b);
		printf("crash_note %.1f ns\n", ((double)(b.tv_sec - a.tv_sec) * 1e9 + (double)(b.tv_nsec - a.tv_nsec)) / 1e6);
	}
	printf(bad ? "%d FAILED\n" : "all passed\n", bad);
	return bad != 0;
}
