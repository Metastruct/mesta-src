/* Crash capture: writes a readable report when the process gets a fatal signal, with the Lua side of things
   as well as the native one. See crash.c for how, and for whose ideas it uses. Linux, x86_64.

   Order of use (all of it on the thread that runs Lua, normally the main thread):

	crash_set_folder("/abs/path/crashes", 20);
	crash_set_versions("mesta 1.2, LOVR 0.19.1");
	crash_install();
	crash_set_lua(&table);                      or crash_add_state(L, "server") after every lua_newstate
	crash_now(CRASH_OWNER, "addon:foo");        what is going on now; "" when it is over
	crash_note("load", "foo/lua/autorun/x.lua");   what happened lately
	crash_remove_state(L);                      before lua_close
	crash_uninstall();
*/
#ifndef MESTA_CRASH_H
#define MESTA_CRASH_H

#include <signal.h>

#ifdef __cplusplus
extern "C" {
#endif

struct lua_State;

/* Takes SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT and SIGUSR2. The handlers that were there before are kept and get
   the signal after the report. May be called again if another library has put its own handlers on top since.
   Returns 1, or 0 with errno. */
int crash_install(void);
/* Puts the old handlers back where ours are still the topmost. */
void crash_uninstall(void);

/* An alternate signal stack for the calling thread, so that a stack overflow there can be reported too.
   crash_install does it for its own thread. Returns 1 or 0. */
int crash_thread(void);
/* Gives it back, before a thread ends that called crash_thread. */
void crash_thread_end(void);

/* Where reports go (made if missing; absolute, as the working folder may change) and how many of each kind stay:
   older crash-*.txt and report-*.txt are deleted here, never while crashing. Without a folder: stderr. */
int crash_set_folder(const char *folder, int keep);

/* A line of free text for the report. */
void crash_set_versions(const char *text);

/* The Lua states. `states` fills in up to max and returns how many. It is called inside the signal handler: only
   read plain memory in it, no locks, no malloc, no Lua. The table is copied. NULL removes it. */
typedef struct {
	struct lua_State *L;	/* the main thread of the state (as from luaL_newstate) */
	const char *realm;	/* "server", "client", ... */
	int tid;		/* the thread that runs it (gettid); 0: the one of crash_install */
} crash_state;

typedef struct {
	int (*states)(void *user, crash_state *out, int max);
	void *user;
} crash_lua;

void crash_set_lua(const crash_lua *table);

/* A ready-made list for the same purpose, used in addition to the table. At most 16; 0 if full. To be called on the
   thread that runs the state; every thread may have states of its own. */
int crash_add_state(struct lua_State *L, const char *realm);
void crash_remove_state(struct lua_State *L);

/* What is going on now, one text per kind (copied, 95 bytes). Cheap enough for each callback (tens of ns).
   Whoever sets it for a nested call puts the outer one back. */
enum { CRASH_OWNER, CRASH_EVENT, CRASH_CHUNK, CRASH_CALL, CRASH_NOW_MAX };
void crash_now(int kind, const char *text);
/* The same for a program that sets it all the time (one store each): crash_label gives a text a number, once and for
   good (47 bytes; 0 if there are too many, 2047), and crash_now_labels()[kind] = number says that it is going on.
   0: nothing, or what crash_now said. */
int crash_label(const char *text);
volatile int *crash_now_labels(void);

/* 1: of strings in Lua variables only the length is reported, unless the function has the same text as a constant in its
   source file; chunks without a name are not quoted. For programs whose variables hold passwords or chat. */
void crash_hide_strings(int on);

/* The ring of breadcrumbs: the last 64 are in the report, with their age. Any thread. */
void crash_note(const char *kind, const char *text);

/* A look at a fatal signal before anything else happens, e.g. for an interrupt that works with SIGSEGV.
   Returns 1 if it was meant for the filter and the program goes on; then there is no report. */
typedef int (*crash_filter)(int sig, siginfo_t *info, void *ucontext);
void crash_set_filter(crash_filter filter);

/* Writes a report and goes on, like `kill -USR2 pid`. The path (valid until the next report), or NULL if it was
   refused (more than one a second, more than 20 in this process). */
const char *crash_report(const char *reason);

#ifdef __cplusplus
}
#endif
#endif
