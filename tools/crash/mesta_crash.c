/* Makes a Lua module of crash.c: mesta_crash.so, loaded by game/lib/crash.lua. tools/build_crash.sh builds it.

   luaopen_mesta_crash(name) tells crash.c about the Lua state that calls it, for as long as that state lives. It has
   to be called once in each state, on the thread that runs it: at the start of the game, and at the start of each
   lovr.thread. Everything else is called by FFI (the functions of crash.h, and the ones here for tests). */

#include "crash.h"

#include "lua.h"
#include "lauxlib.h"
#include "luajit.h"
#include "lj_obj.h"
#include "lj_dispatch.h"

#define KEEP	__attribute__((noinline, noclone, used))

typedef struct { lua_State *L; int is_main; } entry;

static int home_known;	/* once in the life of the process: lovr.event.restart comes on the same thread */

static int on_close(lua_State *L)
{
	entry *e = lua_touserdata(L, 1);
	if (e->L) crash_remove_state(e->L);
	e->L = NULL;
	if (!e->is_main) crash_thread_end();
	return 0;
}

/* Is this the LuaJIT that the headers describe? A wrong version is refused by the linker already (LUAJIT_VERSION_SYM);
   this finds other build flags. */
static int same_luajit(lua_State *L)
{
	global_State *g = G(L);
	lua_State *main = mainthread(g);
	if (main->gct != (uint8_t)~LJ_TTHREAD || G(main) != g) return 0;
	if ((int)(g->gc.total >> 10) != lua_gc(L, LUA_GCCOUNT, 0)) return 0;
	return G2J(g)->param[JIT_P_hotloop] > 0 && G2J(g)->param[JIT_P_hotloop] < 65536;
}

int luaopen_mesta_crash(lua_State *L)
{
	const char *name = luaL_optstring(L, 1, "lua");
	entry *e;
	LUAJIT_VERSION_SYM();
	lua_getfield(L, LUA_REGISTRYINDEX, "mesta_crash");
	if (!lua_isnil(L, -1)) return 0;
	if (!same_luajit(L)) return luaL_error(L, "mesta_crash was built for another LuaJIT: run tools/build_crash.sh");
	e = lua_newuserdata(L, sizeof(*e));
	e->L = NULL;
	e->is_main = !home_known;	/* the game loads it before it starts threads */
	home_known = 1;
	lua_createtable(L, 0, 1);
	lua_pushcfunction(L, on_close);
	lua_setfield(L, -2, "__gc");
	lua_setmetatable(L, -2);
	lua_setfield(L, LUA_REGISTRYINDEX, "mesta_crash");
	if (!e->is_main) crash_thread();
	if (crash_add_state(mainthread(G(L)), name)) e->L = mainthread(G(L));
	return 0;
}

/* -- For the command crash_test (game/lib/crashtest.lua) ------------------- */

#pragma GCC diagnostic ignored "-Winfinite-recursion"
#pragma GCC diagnostic ignored "-Warray-bounds"
KEEP int mesta_crash_test_overflow(volatile char *up)
{
	volatile char a[512];
	a[0] = up ? *up : 1;
	return mesta_crash_test_overflow(a) + a[0];
}

/* Fine 5000 times, for a loop that is compiled by then. */
KEEP int mesta_crash_test_later(int i)
{
	if (i >= 5000) *(volatile int *)16 = i;
	return i;
}
