/* Crash capture (crash.h says how to use it). Written for mesta's Godot version (dev/lua/crash.c there); this copy also
   knows Lua states on other threads, numbered texts for what goes on now, and can keep strings out of the report.

   On a fatal signal a report file is written: signal and address, what was going on, the native stack, the Lua
   stack of the running state (with the place within a compiled trace), breadcrumbs, registers, versions, modules.
   Then the handler that was there before gets the same signal, so the core dump and the exit status stay as they were.

   Ideas from three Garry's Mod modules; no code of theirs is in here:
   - plugin_crashcapture by BlueShank (Apache-2.0, https://github.com/blueshank-gh/plugin_crashcapture): sections
     that are given up alone when they fault, check before every read, symbols from the ELF file, a scan of the
     stack when unwinding fails, locals of the Lua frames, a line of the reason first, other modules' own notes.
   - gmsv_segfault by Python1320 and others (Apache-2.0, https://github.com/python1320/gmsv_segfault):
     SIGUSR2 for a report without a crash, latest.txt, the order of the sections.
   - GCrash by Thomasims (https://github.com/Thomasims/GCrash): the program adds its own data to the report.
   The walk over Lua's stack follows lj_debug.c and lj_snap.c of LuaJIT (MIT, Mike Pall), but through peek().

   Rules inside the handler: no malloc, no stdio, no locks of our own that can hang, nothing of Lua is called and
   nothing of it is changed. Memory that may be broken is only read with peek(), which cannot fault. What is left
   (the unwinder of libgcc, which is not async-signal-safe by the letter) runs in a guarded section: a fault or
   3 seconds without an end throw away that section only. */

#define _GNU_SOURCE
#include "crash.h"

#include <dirent.h>
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <gnu/libc-version.h>
#include <sched.h>
#include <setjmp.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/utsname.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <unwind.h>

/* LuaJIT's own headers: this file has to be built with the same flags as the LuaJIT it is linked with. */
#include "lj_obj.h"
#include "lj_bc.h"
#include "lj_frame.h"
#include "lj_debug.h"
#include "lj_ir.h"
#include "lj_jit.h"
#include "lj_dispatch.h"
#include "luajit.h"

#if !defined(__linux__) || !defined(__x86_64__) || !LJ_FR2
#error "crash.c knows Linux on x86_64 with LuaJIT's GC64 mode only"
#endif

#define ALT_STACK	(256 * 1024)
#define MAX_BYTES	(256 * 1024)	/* of one report */
#define MAX_LIVE	20		/* reports without a crash, per process */
#define MAX_FRAMES	96
#define MAX_LUA		48
#define MAX_STATES	16
#define NOTES		64
#define SECTION_SEC	3

typedef uintptr_t uptr;

#define NO_BCPOS	(~(BCPos)0)	/* as in lj_debug.c */

/* -- What the program tells us -------------------------------------------- */

typedef struct {
	atomic_uint seq;	/* 0 while it is written */
	uint64_t ns;
	int tid;
	char kind[12];
	char text[100];
} note;

static note notes[NOTES];
static atomic_uint note_next;
static char now_text[CRASH_NOW_MAX][96];
static const char *const now_name[CRASH_NOW_MAX] = { "owner", "event", "chunk", "call" };
#define LABELS		2048
static char labels[LABELS][48];			/* [0] stays empty */
static atomic_int label_count = 1;
static volatile int now_label[CRASH_NOW_MAX];	/* written by the program, so checked before use */
static int hide_strings;
static char versions[512];
static char system_text[512];
static char folder[1024];
static int keep_files = 20;
static crash_lua lua_table;
static crash_state own_states[MAX_STATES];
static char own_realm[MAX_STATES][24];
static crash_filter filter;
static long zone_offset;

static uint64_t now_ns(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
}

static int my_tid(void)
{
	return (int)syscall(SYS_gettid);
}

static void copy_text(char *to, const char *from, size_t size)
{
	size_t n = from ? strnlen(from, size - 1) : 0;
	if (n) memcpy(to, from, n);
	to[n] = 0;
}

void crash_now(int kind, const char *text)
{
	if (kind >= 0 && kind < CRASH_NOW_MAX) copy_text(now_text[kind], text, sizeof(now_text[0]));
}

int crash_label(const char *text)
{
	int i = atomic_load(&label_count);
	if (i >= LABELS || (i = atomic_fetch_add(&label_count, 1)) >= LABELS) { atomic_store(&label_count, LABELS); return 0; }
	copy_text(labels[i], text, sizeof(labels[i]));
	return i;
}

volatile int *crash_now_labels(void) { return now_label; }
void crash_hide_strings(int on) { hide_strings = on; }

void crash_note(const char *kind, const char *text)
{
	static __thread int tid;
	unsigned seq = atomic_fetch_add(&note_next, 1);
	note *n = &notes[seq % NOTES];
	if (!tid) tid = my_tid();
	atomic_store(&n->seq, 0);
	n->ns = now_ns();
	n->tid = tid;
	copy_text(n->kind, kind, sizeof(n->kind));
	copy_text(n->text, text, sizeof(n->text));
	atomic_store(&n->seq, seq + 1);
}

void crash_set_versions(const char *text) { copy_text(versions, text, sizeof(versions)); }
void crash_set_filter(crash_filter f) { filter = f; }

void crash_set_lua(const crash_lua *table)
{
	lua_table.states = NULL;
	if (!table) return;
	lua_table.user = table->user;
	lua_table.states = table->states;
}

int crash_add_state(lua_State *L, const char *realm)
{
	static atomic_flag busy = ATOMIC_FLAG_INIT;	/* threads with states of their own may start at the same time */
	int i;
	while (atomic_flag_test_and_set(&busy)) sched_yield();
	for (i = 0; i < MAX_STATES && own_states[i].L; i++) {}
	if (i < MAX_STATES) {
		copy_text(own_realm[i], realm, sizeof(own_realm[i]));
		own_states[i].realm = own_realm[i];
		own_states[i].tid = my_tid();
		atomic_thread_fence(memory_order_seq_cst);
		own_states[i].L = L;
	}
	atomic_flag_clear(&busy);
	return i < MAX_STATES;
}

void crash_remove_state(lua_State *L)
{
	int i;
	for (i = 0; i < MAX_STATES; i++) if (own_states[i].L == L) own_states[i].L = NULL;
}

/* -- Reading memory that may not be there --------------------------------- */

static int mem_fd = -1;	/* /proc/self/mem, where process_vm_readv is forbidden (old containers) */

static int peek(void *to, const void *from, size_t n)
{
	struct iovec a = { to, n }, b = { (void *)from, n };
	ssize_t got = syscall(SYS_process_vm_readv, getpid(), &a, 1UL, &b, 1UL, 0UL);
	if (got == (ssize_t)n) return 1;
	if (got < 0 && (errno == ENOSYS || errno == EPERM) && mem_fd >= 0)
		return pread(mem_fd, to, n, (off_t)(uptr)from) == (ssize_t)n;
	return 0;
}

/* -- Writing the report --------------------------------------------------- */

static int out_fd = -1;
static size_t out_total, out_len;
static char out_buf[4096];
static char report_path[1200];

static void put_all(int fd, const char *s, size_t n)
{
	while (n) {
		ssize_t w = write(fd, s, n);
		if (w < 0 && errno == EINTR) continue;
		if (w <= 0) return;
		s += w;
		n -= (size_t)w;
	}
}

static void flush(void)
{
	if (out_len) put_all(out_fd, out_buf, out_len);
	out_len = 0;
}

static void out_c(char c)
{
	if (out_total >= MAX_BYTES) return;
	out_total++;
	out_buf[out_len++] = c;
	if (out_len == sizeof(out_buf)) flush();
}

static void out(const char *s) { while (*s) out_c(*s++); }

/* Text from outside: at most n bytes, on one line. */
static void out_text(const char *s, size_t n)
{
	size_t i;
	for (i = 0; i < n && s[i]; i++) out_c((unsigned char)s[i] < 32 || s[i] == 127 ? '?' : s[i]);
}

static void out_u(uint64_t v)
{
	char t[24];
	int i = 0;
	do t[i++] = (char)('0' + v % 10); while (v /= 10);
	while (i) out_c(t[--i]);
}

static void out_d(int64_t v)
{
	if (v < 0) { out_c('-'); out_u(0 - (uint64_t)v); } else out_u((uint64_t)v);
}

static void out_0(unsigned v, int width)
{
	unsigned p = 1;
	while (--width) p *= 10;
	for (; p; p /= 10) out_c((char)('0' + v / p % 10));
}

static void out_hex(uint64_t v, int width)
{
	int i = 60;
	while (i > 0 && !(v >> i) && i / 4 >= width) i -= 4;
	for (; i >= 0; i -= 4) out_c("0123456789abcdef"[(v >> i) & 15]);
}

static void out_x(uint64_t v) { out("0x"); out_hex(v, 1); }

static void out_num(double d)
{
	int e = 0;
	uint64_t f;
	if (d != d) { out("nan"); return; }
	if (d < 0) { out_c('-'); d = -d; }
	if (d > 1.7976931348623157e308) { out("inf"); return; }
	if (d == 0) { out_c('0'); return; }
	if (d >= 1e15 || d < 1e-4) {
		while (d >= 10) { d /= 10; e++; }
		while (d < 1) { d *= 10; e--; }
	}
	f = (uint64_t)((d - (double)(uint64_t)d) * 1e6 + 0.5);
	if (f >= 1000000) { f = 0; d += 1; }
	out_u((uint64_t)d);
	if (f) {
		int w = 6;
		while (f % 10 == 0) { f /= 10; w--; }
		out_c('.');
		out_0((unsigned)f, w);
	}
	if (e) { out_c('e'); out_d(e); }
}

/* Year to second, by the zone that was known at crash_install (localtime is not safe here). */
static void date_parts(time_t t, unsigned p[6])
{
	int64_t s = (int64_t)t + zone_offset, days = s / 86400, era, doe, yoe, doy, mp;
	s -= days * 86400;
	p[3] = (unsigned)(s / 3600); p[4] = (unsigned)(s / 60 % 60); p[5] = (unsigned)(s % 60);
	days += 719468;	/* days to a date, after Howard Hinnant's civil_from_days */
	era = days / 146097;
	doe = days - era * 146097;
	yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
	doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
	mp = (5 * doy + 2) / 153;
	p[2] = (unsigned)(doy - (153 * mp + 2) / 5 + 1);
	p[1] = (unsigned)(mp < 10 ? mp + 3 : mp - 9);
	p[0] = (unsigned)(yoe + era * 400 + (p[1] <= 2));
}

/* -- Guarded sections ----------------------------------------------------- */

static atomic_int reporter;		/* the thread that writes a report now, or 0 */
static sigjmp_buf guard;
static volatile sig_atomic_t guard_on;
static volatile uptr guard_addr;
static char timer_mark;			/* its address marks our timer's signal */

static void section(const char *name, void (*fn)(void))
{
	int have_timer, sig;
	struct sigevent ev;
	struct itimerspec at;
	memset(&ev, 0, sizeof(ev));
	memset(&at, 0, sizeof(at));
	ev.sigev_notify = SIGEV_THREAD_ID;
	ev.sigev_signo = SIGUSR2;
	ev.sigev_value.sival_ptr = &timer_mark;
	ev._sigev_un._tid = my_tid();
	at.it_value.tv_sec = SECTION_SEC;
	/* The raw calls: glibc's timer_create may allocate. The kernel's timer id is an int. */
	int id = 0;
	have_timer = syscall(SYS_timer_create, CLOCK_MONOTONIC, &ev, &id) == 0;
	sig = sigsetjmp(guard, 1);
	if (!sig) {
		guard_on = 1;
		if (have_timer) syscall(SYS_timer_settime, id, 0, &at, NULL);
		if (name) { out("\n== "); out(name); out(" ==\n"); }
		fn();
	}
	guard_on = 0;
	if (have_timer) syscall(SYS_timer_delete, id);
	if (sig > 0) {
		out("\n[this section broke off: signal "); out_d(sig); out(" at "); out_x(guard_addr); out("]\n");
	} else if (sig < 0) out("\n[this section broke off: it took too long]\n");
	flush();	/* what is written stays, whatever comes next */
}

/* -- Modules and symbols --------------------------------------------------- */

typedef struct { uptr start, end, bias; unsigned path; } module;
typedef struct { uptr start, end; int mod; } region;	/* executable memory; mod -1: anonymous */

static module mods[512];
static region regions[1024];
static char paths[48 * 1024];
static int mod_count, region_count;
static unsigned path_len;

static uint64_t parse_hex(const char **s)
{
	uint64_t v = 0;
	for (;; (*s)++) {
		char c = **s;
		if (c >= '0' && c <= '9') v = v * 16 + (uint64_t)(c - '0');
		else if (c >= 'a' && c <= 'f') v = v * 16 + (uint64_t)(c - 'a' + 10);
		else return v;
	}
}

/* What has to be taken off an address to get the one in the file (what addr2line wants). */
static uptr load_bias(uptr start)
{
	Elf64_Ehdr eh;
	Elf64_Phdr ph;
	int i;
	if (!peek(&eh, (void *)start, sizeof(eh)) || memcmp(eh.e_ident, ELFMAG, SELFMAG)) return start;
	if (eh.e_type == ET_EXEC) return 0;
	for (i = 0; i < eh.e_phnum && i < 64; i++) {
		if (!peek(&ph, (void *)(start + eh.e_phoff + (uptr)i * sizeof(ph)), sizeof(ph))) break;
		if (ph.p_type == PT_LOAD) return start - (ph.p_vaddr & ~(uptr)4095);
	}
	return start;
}

static void maps_line(const char *s)
{
	uptr a = parse_hex(&s), b;
	const char *path;
	int exec, mod = -1;
	size_t n;
	if (*s++ != '-') return;
	b = parse_hex(&s);
	if (*s++ != ' ') return;
	exec = s[2] == 'x';
	path = strchr(s, '/');
	if (!path && (path = strchr(s, '[')) && strncmp(path, "[vdso]", 6)) path = NULL;
	if (path) {
		n = strlen(path);
		/* Far away it is another mapping of the same file: LÖVR maps its own program to look for a game in it. */
		if (mod_count && !strcmp(paths + mods[mod_count - 1].path, path) && a - mods[mod_count - 1].end < (uptr)1 << 30)
			mods[mod_count - 1].end = b;
		else if (mod_count < 512 && path_len + n + 1 < sizeof(paths)) {
			module *m = &mods[mod_count++];
			memcpy(paths + path_len, path, n + 1);
			m->start = a; m->end = b; m->path = path_len;
			m->bias = load_bias(a);
			path_len += (unsigned)n + 1;
		} else path = NULL;
		if (path) mod = mod_count - 1;
	}
	if (exec && region_count < 1024) {
		region *r = &regions[region_count++];
		r->start = a; r->end = b; r->mod = mod;
	}
}

static void read_maps(void)
{
	static char buf[8192];
	int fd = open("/proc/self/maps", O_RDONLY | O_CLOEXEC);
	size_t have = 0;
	ssize_t n;
	mod_count = region_count = 0;
	path_len = 0;
	if (fd < 0) return;
	while ((n = read(fd, buf + have, sizeof(buf) - 1 - have)) > 0) {
		char *line = buf, *end;
		have += (size_t)n;
		buf[have] = 0;
		while ((end = strchr(line, '\n'))) {
			*end = 0;
			maps_line(line);
			line = end + 1;
		}
		have -= (size_t)(line - buf);
		memmove(buf, line, have);
		if (have == sizeof(buf) - 1) have = 0;
	}
	close(fd);
}

static const region *region_of(uptr pc)
{
	int i;
	for (i = 0; i < region_count; i++) if (pc >= regions[i].start && pc < regions[i].end) return &regions[i];
	return NULL;
}

/* The files of the last modules asked for stay mapped until the end of the report. */
static struct { int mod; const uint8_t *data; size_t size; } files[8];
static int file_next;

static const uint8_t *module_file(int mod, size_t *size)
{
	struct stat st;
	int i, fd;
	void *p = MAP_FAILED;
	for (i = 0; i < 8; i++) if (files[i].mod == mod + 1) { *size = files[i].size; return files[i].data; }
	i = file_next++ % 8;
	if (files[i].data) munmap((void *)files[i].data, files[i].size);
	files[i].mod = mod + 1;
	files[i].data = NULL;
	files[i].size = 0;
	fd = open(paths + mods[mod].path, O_RDONLY | O_CLOEXEC);
	if (fd >= 0) {
		if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > (off_t)sizeof(Elf64_Ehdr))
			p = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
		close(fd);
	}
	if (p == MAP_FAILED) return NULL;
	files[i].data = p;
	files[i].size = (size_t)st.st_size;
	*size = files[i].size;
	return p;
}

static void close_files(void)
{
	int i;
	for (i = 0; i < 8; i++) {
		if (files[i].data) munmap((void *)files[i].data, files[i].size);
		files[i].mod = 0;
		files[i].data = NULL;
	}
}

/* The function an address of the file lies in: from .symtab if the file has one, else .dynsym. */
static const char *symbol(int mod, uptr addr, uptr *offset)
{
	size_t size, i, k;
	const uint8_t *f = module_file(mod, &size);
	const Elf64_Ehdr *eh = (const void *)f;
	const Elf64_Shdr *sh;
	unsigned type;
	if (!f || memcmp(eh->e_ident, ELFMAG, SELFMAG) || eh->e_ident[EI_CLASS] != ELFCLASS64) return NULL;
	if (eh->e_shoff > size || eh->e_shnum > (size - eh->e_shoff) / sizeof(*sh)) return NULL;
	sh = (const void *)(f + eh->e_shoff);
	for (type = SHT_SYMTAB; ; type = SHT_DYNSYM) {
		for (i = 0; i < eh->e_shnum; i++) {
			const Elf64_Shdr *st;
			const Elf64_Sym *sym;
			if (sh[i].sh_type != type || sh[i].sh_link >= eh->e_shnum) continue;
			st = &sh[sh[i].sh_link];
			if (sh[i].sh_offset > size || sh[i].sh_size > size - sh[i].sh_offset) continue;
			if (st->sh_offset > size || st->sh_size > size - st->sh_offset || !st->sh_size) continue;
			if (f[st->sh_offset + st->sh_size - 1]) continue;
			sym = (const void *)(f + sh[i].sh_offset);
			for (k = 0; k < sh[i].sh_size / sizeof(*sym); k++) {
				unsigned t = ELF64_ST_TYPE(sym[k].st_info);
				if ((t != STT_FUNC && t != STT_GNU_IFUNC) || !sym[k].st_shndx) continue;
				if (addr < sym[k].st_value || sym[k].st_name >= st->sh_size) continue;
				if (addr - sym[k].st_value >= (sym[k].st_size ? sym[k].st_size : 1)) continue;
				*offset = addr - sym[k].st_value;
				return (const char *)f + st->sh_offset + sym[k].st_name;
			}
		}
		if (type == SHT_DYNSYM) return NULL;
	}
}

/* "libfoo.so+0x1234 (name+0x10)". Return addresses are looked up one byte earlier, within the call. */
static void out_code(uptr pc, int is_return)
{
	const region *r = region_of(pc - (uptr)is_return);
	const char *path, *base, *name;
	uptr offset;
	out_x(pc);
	if (!r) { out("  (no code there)"); return; }
	if (r->mod < 0) { out("  (generated code)"); return; }
	path = paths + mods[r->mod].path;
	base = strrchr(path, '/');
	out("  "); out_text(base ? base + 1 : path, 200);
	out_c('+'); out_x(pc - mods[r->mod].bias);
	if (path[0] != '/' || strstr(path, " (deleted)")) return;
	name = symbol(r->mod, pc - mods[r->mod].bias - (uptr)is_return, &offset);
	if (name) { out("  "); out_text(name, 300); out_c('+'); out_x(offset + (uptr)is_return); }
}

/* -- The crash itself ------------------------------------------------------ */

static int c_sig, c_tid, home_tid;
static siginfo_t c_info;
static ucontext_t *c_uc;
static const char *c_reason;
static uptr native[MAX_FRAMES];	/* [0] is where it happened, the others are return addresses */
static int native_count;

#define REG(name)	((uptr)c_uc->uc_mcontext.gregs[REG_##name])

static const char *sig_name(int s)
{
	switch (s) {
	case SIGSEGV: return "SIGSEGV (bad memory access)";
	case SIGBUS: return "SIGBUS (memory access without anything behind it)";
	case SIGILL: return "SIGILL (invalid instruction, also a deliberate trap)";
	case SIGFPE: return "SIGFPE (integer division)";
	case SIGABRT: return "SIGABRT (the program gave up by itself)";
	case SIGUSR2: return "SIGUSR2 (a report was asked for, no crash)";
	}
	return "unknown signal";
}

static int has_lua(int tid)
{
	int i;
	if (tid == home_tid) return 1;
	for (i = 0; i < MAX_STATES; i++) if (own_states[i].L && own_states[i].tid == tid) return 1;
	return 0;
}

static void write_head(void)
{
	unsigned p[6];
	struct timespec t;
	char name[17] = "";
	int fd, i;
	clock_gettime(CLOCK_REALTIME, &t);
	date_parts(t.tv_sec, p);
	out(c_sig == SIGUSR2 ? "mesta report\n" : "mesta crash report\n");
	out("time     "); out_0(p[0], 4); out_c('-'); out_0(p[1], 2); out_c('-'); out_0(p[2], 2); out_c(' ');
	out_0(p[3], 2); out_c(':'); out_0(p[4], 2); out_c(':'); out_0(p[5], 2);
	out(" (UTC"); out(zone_offset < 0 ? "-" : "+"); out_num((double)labs(zone_offset) / 3600); out(")\n");
	out("signal   "); out_d(c_sig); out_c(' '); out(sig_name(c_sig)); out(", code "); out_d(c_info.si_code); out_c('\n');
	if (c_reason) { out("reason   "); out_text(c_reason, 300); out_c('\n'); }
	if (c_sig != SIGUSR2 && c_info.si_code <= 0) {
		out("sent by  process "); out_d(c_info.si_pid);
		out(c_info.si_pid == getpid() ? " (this one)\n" : " (another one)\n");
	} else if (c_sig != SIGUSR2) {
		uptr a = (uptr)c_info.si_addr;
		out("address  ");
		if (c_info.si_code == SI_KERNEL) out("not known (the kernel does not say it for addresses of impossible form)");
		else out_x(a);
		if (c_sig == SIGSEGV) {
			uptr err = REG(ERR);
			out((err & 16) ? ", jumped there" : (err & 2) ? ", writing" : ", reading");
			if (c_info.si_code != SI_KERNEL) {
				if (a < 65536) out(" (a null pointer, or a field of one)");
				else if (a + 65536 > REG(RSP) && a < REG(RSP) + 65536) out(" (at the stack pointer: stack overflow)");
			}
		}
		out_c('\n');
	}
	out("process  "); out_d(getpid()); out(", thread "); out_d(c_tid);
	fd = open("/proc/thread-self/comm", O_RDONLY | O_CLOEXEC);
	if (fd >= 0) {
		ssize_t n = read(fd, name, 16);
		if (n > 0 && name[n - 1] == '\n') name[n - 1] = 0;
		close(fd);
	}
	out(" \""); out_text(name, 16); out(has_lua(c_tid) ? "\", one with Lua\n" : "\", one without Lua\n");
	for (i = 0; i < CRASH_NOW_MAX; i++) {
		int label = now_label[i];
		const char *text = label > 0 && label < LABELS ? labels[label] : now_text[i];
		if (!text[0]) continue;
		out(now_name[i]); out("    "); out_text(text, 95);
		out(c_tid == home_tid ? "\n" : "  (in the main thread)\n");
	}
}

static _Unwind_Reason_Code on_frame(struct _Unwind_Context *ctx, void *arg)
{
	int before = 0;
	uptr pc = _Unwind_GetIPInfo(ctx, &before);
	(void)arg;
	if (!native_count) {
		if (pc != REG(RIP)) return _URC_NO_REASON;	/* still the handler itself */
	} else if (!pc) return _URC_END_OF_STACK;
	native[native_count++] = pc;
	/* Not on through a trace: LuaJIT describes its frame without the spill slots a trace may add, and the unwinder
	   ends in garbage or in abort(). */
	const region *r = region_of(pc - (native_count > 1));
	if (r && r->mod < 0) return _URC_END_OF_STACK;
	return native_count < MAX_FRAMES ? _URC_NO_REASON : _URC_END_OF_STACK;
}

static void collect_native(void)
{
	_Unwind_Backtrace(on_frame, NULL);
}

static int after_call(uptr v)
{
	uint8_t b[7];
	if (!region_of(v - 1) || !peek(b, (void *)(v - 7), 7)) return 0;
	if (b[2] == 0xe8) return 1;	/* call rel32, else call by register or memory: ff /2 of 2 to 7 bytes */
	return (b[5] == 0xff && (b[6] & 0x38) == 0x10) || (b[4] == 0xff && (b[5] & 0x38) == 0x10) ||
		(b[3] == 0xff && (b[4] & 0x38) == 0x10) || (b[1] == 0xff && (b[2] & 0x38) == 0x10) ||
		(b[0] == 0xff && (b[1] & 0x38) == 0x10);
}

/* Words on the stack that look like return addresses, for when the unwinder gets nowhere. */
static uptr stack_word(uptr *at, uptr end)
{
	static uptr chunk[512];
	static uptr chunk_at;
	uptr v;
	for (; *at < end; *at += 8) {
		uptr k = (*at >> 12) << 12;
		if (k != chunk_at) {
			chunk_at = 0;
			if (!peek(chunk, (void *)k, 4096)) return 0;
			chunk_at = k;
		}
		v = chunk[(*at - k) / 8];
		if (region_of(v) && after_call(v)) { *at += 8; return v; }
	}
	chunk_at = 0;	/* the next report has to read anew */
	return 0;
}

static void write_native(void)
{
	int i, good = 0;
	if (!native_count) { native[0] = REG(RIP); native_count = 1; }
	if (native_count == 1 && !region_of(native[0])) {	/* a call to nowhere: the return address is on top */
		uptr r;
		if (peek(&r, (void *)REG(RSP), 8) && region_of(r)) native[native_count++] = r;
	}
	for (i = 0; i < native_count; i++) {
		out_c('#'); out_d(i); out(i < 10 ? "   " : "  ");
		out_code(native[i], i > 0);
		out_c('\n');
		good += region_of(native[i]) != NULL;
	}
	{
		const region *r = region_of(native[native_count - 1] - (native_count > 1));
		if (r && r->mod < 0) { out("Compiled Lua called this. "); good = 0; } else if (good < 4) out("The unwinder did not get far. ");
	}
	if (native_count == MAX_FRAMES) out("... (more)\n");
	if (good < 4) {
		uptr at = REG(RSP) & ~(uptr)7, end = at + 65536, v;
		out("What looks like return addresses on the stack (old ones may be among them):\n");
		for (i = 0; i < 40 && (v = stack_word(&at, end)); i++) {
			out("  ["); out_x(at - 8); out("] ");
			out_code(v, 1);
			out_c('\n');
		}
	}
}

static void write_registers(void)
{
	static const struct { const char *name; int reg; } r[] = {
		{ "rax", REG_RAX }, { "rbx", REG_RBX }, { "rcx", REG_RCX }, { "rdx", REG_RDX }, { "rsi", REG_RSI },
		{ "rdi", REG_RDI }, { "rbp", REG_RBP }, { "rsp", REG_RSP }, { "r8 ", REG_R8 }, { "r9 ", REG_R9 },
		{ "r10", REG_R10 }, { "r11", REG_R11 }, { "r12", REG_R12 }, { "r13", REG_R13 }, { "r14", REG_R14 },
		{ "r15", REG_R15 }, { "rip", REG_RIP }, { "efl", REG_EFL }, { "err", REG_ERR }, { "cr2", REG_CR2 },
	};
	uint8_t code[24];
	unsigned i;
	for (i = 0; i < sizeof(r) / sizeof(r[0]); i++) {
		out(r[i].name); out_c(' '); out_hex((uint64_t)c_uc->uc_mcontext.gregs[r[i].reg], 16);
		out(i % 4 == 3 ? "\n" : "  ");
	}
	if (!peek(code, (void *)REG(RIP), sizeof(code))) return;
	out("code at rip:");
	for (i = 0; i < sizeof(code); i++) { out_c(' '); out_hex(code[i], 2); }
	out_c('\n');
}

/* -- The Lua side ---------------------------------------------------------- */

static global_State l_g;	/* copy of the state being looked at */
static jit_State *l_J;

static int peek_str(GCstr *s, char *to, size_t size, size_t *len)
{
	GCstr h;
	size_t n;
	if (!peek(&h, s, sizeof(h)) || h.gct != (uint8_t)~LJ_TSTR) return 0;
	n = h.len < size - 1 ? h.len : size - 1;
	if (n && !peek(to, s + 1, n)) return 0;
	to[n] = 0;
	if (len) *len = h.len;
	return 1;
}

static void out_str(GCstr *s, size_t max)
{
	static char t[256];
	if (max > sizeof(t)) max = sizeof(t);
	if (peek_str(s, t, max, NULL)) out_text(t, max); else out_c('?');
}

#define NAME_CHARS	"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./ "

static void out_chunk(GCproto *pt)
{
	static char t[256];
	char *nl;
	if (!peek_str(strref(pt->chunkname), t, sizeof(t), NULL)) { out("?"); return; }
	if (t[0] == '@' || t[0] == '=') { out_text(t + 1, sizeof(t)); return; }
	if ((nl = strchr(t, '\n'))) *nl = 0;
	/* A chunk without a name is called by its text: only what looks like a name is shown then. */
	if (hide_strings && (nl || strlen(t) > 60 || t[strspn(t, NAME_CHARS)])) { out("[string]"); return; }
	out("[string \""); out_text(t, 60); out("\"]");
}

/* A function, checked: 2 Lua (pt filled in), 1 C, 0 not a function. */
static int read_func(GCfunc *fn, GCfuncC *f, GCproto *pt, GCproto **ptp)
{
	if (!peek(f, fn, offsetof(GCfuncC, upvalue)) || f->gct != (uint8_t)~LJ_TFUNC) return 0;
	if (f->ffid != FF_LUA) return 1;
	*ptp = (GCproto *)(mref(f->pc, char) - sizeof(GCproto));
	return peek(pt, *ptp, sizeof(GCproto)) && pt->gct == (uint8_t)~LJ_TPROTO ? 2 : 0;
}

/* Position in the bytecode, or NO_BCPOS. `next` is the instruction after the one that runs. */
static BCPos bc_position(GCproto *at, GCproto *pt, const BCIns *next)
{
	uptr bc = (uptr)at + sizeof(GCproto), pc = (uptr)next;
	if (pc <= bc || pc > bc + (uptr)pt->sizebc * 4 || (pc & 3)) return NO_BCPOS;
	return (BCPos)((pc - bc) / 4 - 1);
}

static BCLine bc_line(GCproto *pt, BCPos pc)
{
	const uint8_t *info = (const uint8_t *)proto_lineinfo(pt);
	uint32_t v = 0;
	int w = pt->numline < 256 ? 1 : pt->numline < 65536 ? 2 : 4;
	if (pc == NO_BCPOS || pc > pt->sizebc || !info) return -1;
	if (pc == pt->sizebc) return pt->firstline + pt->numline;
	if (pc-- == 0) return pt->firstline;
	if (!peek(&v, info + (size_t)pc * (size_t)w, (size_t)w)) return -1;
	return pt->firstline + (BCLine)v;
}

static void out_place(GCproto *pt, BCPos pc)
{
	BCLine line = bc_line(pt, pc);
	if (pt->firstline == ~(BCLine)0) { out("[builtin in Lua]"); return; }
	out_chunk(pt);
	out_c(':');
	if (line >= 0) out_d(line); else out_c('?');
}

static unsigned uleb(const uint8_t **p, const uint8_t *end)
{
	unsigned v = 0, shift = 0;
	while (*p < end) {
		uint8_t b = *(*p)++;
		if (shift < 32) v |= (unsigned)(b & 127) << shift;
		if (b < 128) break;
		shift += 7;
	}
	return v;
}

/* Name of a local by its slot, or NULL. */
static const char *local_name(GCproto *at, GCproto *pt, BCPos pc, BCReg slot)
{
	static uint8_t info[4096];
	const uint8_t *p = info, *end, *from = proto_varinfo(pt);
	uptr rest = (uptr)at + pt->sizept - (uptr)from;	/* the names are at the end of the prototype */
	BCPos last = 0;
	if (!from || pc == NO_BCPOS || rest > pt->sizept) return NULL;
	if (rest > sizeof(info) - 1) rest = sizeof(info) - 1;
	if (!peek(info, from, rest)) return NULL;
	info[rest] = 0;
	end = info + rest;
	while (p < end) {
		const uint8_t *name = p;
		BCPos start, stop;
		if (*p == VARNAME_END) break;
		if (*p >= VARNAME__MAX) while (p < end && *p) p++;
		p++;
		last = start = last + uleb(&p, end);
		if (start > pc) break;
		stop = start + uleb(&p, end);
		if (pc < stop && slot-- == 0) return *name < VARNAME__MAX ? "(for)" : (const char *)name;
	}
	return NULL;
}

static GCstr *proto_string(GCproto *pt, BCReg d)
{
	GCRef r;
	return peek(&r, mref(pt->k, GCRef) + ~(ptrdiff_t)d, sizeof(r)) ? gco2str(gcref(r)) : NULL;
}

/* How the caller names what it calls (as lj_debug_slotname, without upvalues and moves). */
static void out_called(GCproto *at, GCproto *pt, BCPos pc)
{
	const BCIns *bc = (const BCIns *)((char *)at + sizeof(GCproto));
	BCIns ins;
	BCReg slot;
	const char *local;
	int i;
	if (pc == NO_BCPOS || pc >= pt->sizebc || !peek(&ins, bc + pc, 4)) return;
	if (bc_op(ins) >= BC__MAX || bcmode_mm(bc_op(ins)) != MM_call || bc_op(ins) == BC_ITERC) return;
	slot = bc_a(ins);
	if ((local = local_name(at, pt, pc, slot))) { out(", calling "); out_text(local, 80); return; }
	for (i = 0; i < 200 && pc > 1; i++) {
		BCOp op;
		if (!peek(&ins, bc + --pc, 4) || (op = bc_op(ins)) >= BC__MAX) return;
		if (bcmode_a(op) == BCMbase && slot >= bc_a(ins) && (op != BC_KNIL || slot <= bc_d(ins))) return;
		if (bcmode_a(op) != BCMdst || bc_a(ins) != slot) continue;
		if (op == BC_GGET) { out(", calling "); out_str(proto_string(pt, bc_d(ins)), 80); }
		else if (op == BC_TGETS) { out(", calling ."); out_str(proto_string(pt, bc_c(ins)), 80); }
		return;
	}
}

/* Is the string written in the source of this function? Then it is no secret. Code typed into a console is no source. */
static int is_literal(GCproto *pt, GCstr *s)
{
	char first[2];
	MSize i;
	if (!peek_str(strref(pt->chunkname), first, sizeof(first), NULL) || first[0] != '@') return 0;
	for (i = 0; i < pt->sizekgc && i < 4096; i++) if (proto_string(pt, i) == s) return 1;
	return 0;
}

static void out_value(GCproto *of, const TValue *v)
{
	uint32_t t = itype(v);
	if (tvisnum(v)) { out_num(v->n); return; }
	if (tvisint(v)) { out_d(intV(v)); return; }
	if (tvisnil(v)) { out("nil"); return; }
	if (tvisfalse(v)) { out("false"); return; }
	if (tvistrue(v)) { out("true"); return; }
	if (tvislightud(v)) { out("light userdata"); return; }
	if (t == LJ_TSTR && hide_strings && !is_literal(of, gco2str(gcval(v)))) {
		GCstr s;
		out("string of ");
		if (peek(&s, gcval(v), sizeof(s))) out_u(s.len); else out_c('?');
		out(" bytes");
		return;
	}
	if (t == LJ_TSTR) { out_c('"'); out_str(gco2str(gcval(v)), 60); out_c('"'); return; }
	switch (t) {
	case LJ_TTHREAD: out("thread "); break;
	case LJ_TFUNC: {
		GCfuncC f;
		GCproto pt, *at;
		int kind = read_func(gco2func(gcval(v)), &f, &pt, &at);
		out("function ");
		if (kind == 2) { out_chunk(&pt); out_c(':'); out_d(pt.firstline); return; }
		break;
	}
	case LJ_TCDATA: {
		GCcdata cd;
		out("cdata ");
		if (peek(&cd, gcval(v), sizeof(cd))) { out("ctype "); out_d(cd.ctypeid); out_c(' '); }
		break;
	}
	case LJ_TTAB: out("table "); break;
	case LJ_TUDATA: out("userdata "); break;
	default: out("? ");
	}
	out_x((uptr)gcval(v));
}

static void out_locals(GCproto *at, GCproto *pt, BCPos pc, const TValue *base)
{
	BCReg s;
	int n = 0;
	for (s = 0; s < pt->framesize && n < 12; s++) {
		const char *name = local_name(at, pt, pc, s);
		TValue v;
		if (!name || !peek(&v, base + s, sizeof(v))) break;
		out(n++ ? ", " : "         ");
		out_text(name, 40); out(" = "); out_value(pt, &v);
	}
	if (n) out_c('\n');
}

/* The instruction a function on top of the stack stood at, from the C frame (as debug_framepc). */
static const BCIns *cframe_pc_of(lua_State *L, lua_State *Lc, const TValue *next)
{
	char *cf = cframe_raw(Lc->cframe);
	const TValue *f = Lc->base - 1;
	int32_t nres;
	uptr pc = 0;
	int i;
	if (!cf) return NULL;
	for (i = 0; next && i < 1000; i++) {	/* a function below pcall, a hook, a C boundary: find its C frame */
		int64_t link;
		while (cf && peek(&nres, cf + CFRAME_OFS_NRES, 4) && nres < 0 &&
			f < (TValue *)(mref(Lc->stack, char) - nres)) {
			void *prev;
			if (!peek(&prev, cf + CFRAME_OFS_PREV, 8)) return NULL;
			cf = cframe_raw(prev);
		}
		if (!cf) return NULL;
		if (f < next) break;
		if (!peek(&link, f, 8)) return NULL;
		if ((link & FRAME_TYPE) == FRAME_LUA) {
			BCIns call;
			if (!peek(&call, (BCIns *)link - 1, 4)) return NULL;
			f -= 2 + bc_a(call);
		} else {
			uint64_t cont = 0;
			if ((link & FRAME_TYPEP) == FRAME_CONT) peek(&cont, f - 3, 8);
			if ((link & FRAME_TYPE) == FRAME_C ||
				((link & FRAME_TYPEP) == FRAME_CONT && cont == LJ_CONT_FFI_CALLBACK)) {
				void *prev;
				if (!peek(&prev, cf + CFRAME_OFS_PREV, 8)) return NULL;
				cf = cframe_raw(prev);
				if (!cf) return NULL;
			}
			f = (const TValue *)((const char *)f - (link & ~(int64_t)FRAME_TYPEP));
		}
	}
	if (!peek(&pc, cf + CFRAME_OFS_PC, 8) || pc == (uptr)L) return NULL;
	return (const BCIns *)pc;
}

/* All frames of one coroutine. `top_pc`: the next instruction of the function on top, if a trace told it. */
static void out_stack(lua_State *L, lua_State *Lc, const TValue *base, const BCIns *top_pc, int stale)
{
	const TValue *bot = tvref(Lc->stack) + 1, *lim = bot + Lc->stacksize;
	const TValue *frame = base - 1, *next = NULL;
	int level = 0, skip = 0, guard_count = 0;
	if (frame <= bot || frame >= lim) { out("  (nothing on the stack)\n"); return; }
	while (frame > bot && frame < lim && guard_count++ < 100000) {
		TValue slot[2];	/* function, link */
		int64_t link;
		GCfunc *fn;
		if (!peek(slot, frame - 1, sizeof(slot))) { out("  (the stack cannot be read here)\n"); return; }
		link = slot[1].ftsz;
		fn = (GCfunc *)gcval(&slot[0]);
		if ((void *)fn != (void *)L && !skip) {
			GCfuncC f;
			GCproto pt, *at = NULL;
			int kind = read_func(fn, &f, &pt, &at);
			if (level >= MAX_LUA) { out("  ... (more)\n"); return; }
			out(level < 10 ? "  " : " "); out_d(level); out("  ");
			if (kind == 2) {
				const BCIns *pc = NULL;
				BCPos pos;
				if (!next) pc = top_pc ? top_pc : cframe_pc_of(L, Lc, NULL);
				else {
					int64_t nl = 0;
					peek(&nl, next, 8);
					if ((nl & FRAME_TYPE) == FRAME_LUA) pc = (const BCIns *)nl;
					else if ((nl & FRAME_TYPEP) == FRAME_CONT) peek(&pc, next - 2, 8);
					else pc = cframe_pc_of(L, Lc, next);
				}
				pos = bc_position(at, &pt, pc);
				out_place(&pt, pos);
				if (pt.firstline != ~(BCLine)0) { out(", function of line "); out_d(pt.firstline); }
				if (next) out_called(at, &pt, pos);
				if (stale && !level) out(" (the trace began in this one)");
				out_c('\n');
				if (level < 8 && pos != NO_BCPOS) out_locals(at, &pt, pos, frame + 1);
			} else if (kind == 1) {
				if (f.ffid > FF_C) { out("[builtin #"); out_d(f.ffid); out("] "); } else out("[C] ");
				out_code((uptr)f.f, 0);
				out_c('\n');
			} else out("(not a function)\n");
			level++;
		}
		skip = 0;
		next = frame;
		if ((link & FRAME_TYPE) == FRAME_LUA) {
			BCIns call;
			if (!peek(&call, (BCIns *)link - 1, 4)) { out("  (a broken link)\n"); return; }
			frame -= 2 + bc_a(call);
		} else {
			if ((link & FRAME_TYPEP) == FRAME_VARG) skip = 1;	/* the same function once more */
			if ((link & ~(int64_t)FRAME_TYPEP) <= 0) { out("  (a broken link)\n"); return; }
			frame = (const TValue *)((const char *)frame - (link & ~(int64_t)FRAME_TYPEP));
		}
	}
}

static void *trace_base_func;	/* the function on the Lua stack a trace runs in */

static int trace_at(TraceNo n, GCtrace *T)
{
	GCRef *list, r;
	MSize size;
	if (!peek(&list, &l_J->trace, sizeof(list)) || !peek(&size, &l_J->sizetrace, sizeof(size))) return 0;
	return n > 0 && n < size && peek(&r, &list[n], sizeof(r)) && gcref(r) &&
		peek(T, gcref(r), sizeof(*T)) && T->gct == (uint8_t)~LJ_TTRACE;
}

static int in_trace(const GCtrace *T, uptr pc)
{
	return pc >= (uptr)T->mcode && pc < (uptr)T->mcode + T->szmcode;
}

/* The trace that has this machine code. */
static TraceNo trace_of(uptr pc, GCtrace *T)
{
	MSize size = 0, i;
	peek(&size, &l_J->sizetrace, sizeof(size));
	for (i = 1; i < size && i < 65536; i++) if (trace_at(i, T) && in_trace(T, pc)) return i;
	return 0;
}

/* A snapshot of a trace: where the interpreter would go on from there. Functions that were compiled into the trace
   are not on the Lua stack, only in here. Returns the next instruction of the outermost function, which is on it. */
static const BCIns *out_snapshot(GCtrace *T, int number)
{
	static SnapEntry map[256 + 2];
	SnapShot s;
	struct { GCfunc *fn; const BCIns *caller; } in[16];
	int i, count = 0;
	const BCIns *at;
	GCproto pt, *ptp;
	GCfuncC f;
	uint64_t pcbase;
	if (!peek(&s, &T->snap[number], sizeof(s)) ||
		!peek(map, &T->snapmap[s.mapofs], ((size_t)s.nent + 2) * sizeof(SnapEntry))) { out("  *  ?\n"); return NULL; }
	memcpy(&pcbase, &map[s.nent], 8);
	at = (const BCIns *)(pcbase >> 8) + 1;
	for (i = 0; i + 1 < s.nent && count < 16; i++) {
		IRIns a[2], b[2];
		if (snap_slot(map[i]) < 2 || !(map[i + 1] & SNAP_FRAME) || snap_slot(map[i + 1]) != snap_slot(map[i]) + 1) continue;
		if (!peek(a, &T->ir[snap_ref(map[i])], sizeof(a)) || a[0].o != IR_KGC) continue;
		if (!peek(b, &T->ir[snap_ref(map[i + 1])], sizeof(b)) || (b[0].o != IR_KNUM && b[0].o != IR_KINT64)) continue;
		in[count].fn = (GCfunc *)gcref(a[1].gcr);
		in[count++].caller = (b[1].tv.ftsz & FRAME_TYPE) == FRAME_LUA ? (const BCIns *)b[1].tv.ftsz : NULL;
	}
	while (count--) {
		if (read_func(in[count].fn, &f, &pt, &ptp) == 2) {
			out("  *  "); out_place(&pt, bc_position(ptp, &pt, at));
			out(", function of line "); out_d(pt.firstline); out(", compiled into the trace\n");
		}
		at = in[count].caller;
	}
	if (read_func((GCfunc *)trace_base_func, &f, &pt, &ptp) == 2) {
		out("  *  "); out_place(&pt, bc_position(ptp, &pt, at)); out_c('\n');
	}
	return at;
}

/* Functions among the constants of a trace: mostly those that were compiled into it. */
static void out_trace_functions(GCtrace *T)
{
	IRRef ref;
	int n = 0;
	for (ref = T->nk; ref < REF_TRUE && n < 12; ref++) {
		IRIns ir[2];
		GCproto pt, *at;
		GCfuncC f;
		if (!peek(ir, &T->ir[ref], sizeof(ir))) return;
		if (ir[0].o == IR_KGC && read_func((GCfunc *)gcref(ir[1].gcr), &f, &pt, &at) == 2 && pt.firstline != ~(BCLine)0) {
			out(n++ ? ", " : "  functions it calls or contains: ");
			out_chunk(&pt); out_c(':'); out_d(pt.firstline);
		}
		if (ir[0].o == IR_KGC || ir[0].o == IR_KNUM || ir[0].o == IR_KINT64 || ir[0].o == IR_KPTR || ir[0].o == IR_KKPTR) ref++;
	}
	if (n) out_c('\n');
}

/* The snapshots around `pc` say between which lines it is. */
static const BCIns *out_trace_place(GCtrace *T, uptr pc)
{
	uint32_t off = (uint32_t)(pc - (uptr)T->mcode);
	int i, found = 0;
	const BCIns *at;
	SnapShot s;
	for (i = 0; i < T->nsnap && peek(&s, &T->snap[i], sizeof(s)) && s.mcofs <= off; i++) found = i;
	out("  the last known place before (snapshot "); out_d(found); out(" of "); out_d(T->nsnap); out("):\n");
	at = out_snapshot(T, found);
	if (found + 1 < T->nsnap) { out("  the next known place after it:\n"); out_snapshot(T, found + 1); }
	return at;
}

static const BCIns *out_trace(TraceNo n, GCtrace *T, uptr pc)
{
	static const char *const link[] = { "unfinished", "goes on in a root trace", "loop", "tail recursion", "up-recursion",
		"down-recursion", "back to the interpreter", "return to the interpreter", "stitched" };
	GCproto pt;
	GCproto *at = (GCproto *)gcref(T->startpt);
	out("  in compiled code: trace "); out_d(n);
	if (T->root) { out(", side trace of "); out_d(T->root); }
	out(", "); out(T->linktype < 9 ? link[T->linktype] : "?");
	if (T->link && T->link != n) { out(" (trace "); out_d(T->link); out_c(')'); }
	out(", began at ");
	if (peek(&pt, at, sizeof(pt)) && pt.gct == (uint8_t)~LJ_TPROTO)
		out_place(&pt, bc_position(at, &pt, mref(T->startpc, const BCIns) + 1));
	else out_c('?');
	out_c('\n');
	out_trace_functions(T);
	if (!pc) { out("  no return address into it was found\n"); return NULL; }
	out("  machine code "); out_x((uptr)T->mcode); out(", "); out_d(T->szmcode); out(" bytes, at +");
	out_x(pc - (uptr)T->mcode); out_c('\n');
	return out_trace_place(T, pc);
}

static void out_state(lua_State *main, const char *realm, int tid)
{
	static const char *const vm[] = { "interpreter", "a C function", "garbage collector", "leaving a trace",
		"recording a trace", "optimising a trace", "assembling a trace" };
	static GCtrace T;
	lua_State M, C, *L;
	const TValue *base;
	const BCIns *pc = NULL;
	int32_t vs;
	int i, here = c_tid == tid, in_code = 0;
	global_State *g;
	out("state "); if (realm) out_text(realm, 24); out_c(' '); out_x((uptr)main);
	if (tid != home_tid) { out(" of thread "); out_d(tid); }
	if (!peek(&M, main, sizeof(M)) || M.gct != (uint8_t)~LJ_TTHREAD || !peek(&l_g, g = mref(M.glref, global_State), sizeof(l_g))) {
		out(": not a Lua state (closed, or overwritten)\n");
		return;
	}
	l_J = G2J(g);
	vs = l_g.vmstate;
	L = gco2th(gcref(l_g.cur_L));
	if (!L || !peek(&C, L, sizeof(C)) || C.gct != (uint8_t)~LJ_TTHREAD) { L = main; C = M; }
	out(", "); out_u(l_g.gc.total / 1024); out(" KB");
	if (!C.cframe && !M.cframe) { out(", not running\n"); return; }
	out(", running: ");
	if (vs >= 0) out("compiled code"); else out(~vs < 7 ? vm[~vs] : "?");
	out_c('\n');
	base = C.base;
	if (vs >= 0) {
		uptr at = 0;
		TraceNo n = (TraceNo)vs;
		int ok = trace_at(n, &T);
		if (tvref(l_g.jit_base)) { base = tvref(l_g.jit_base); in_code = 1; }
		if (here) {
			for (i = 0; ok && !at && i < native_count; i++)
				if (in_trace(&T, native[i] - (i > 0))) at = native[i] - (i > 0);
			if (!at) for (i = 0; !at && i < native_count; i++) {
				const region *r = region_of(native[i]);	/* another trace than the state says */
				if (r && r->mod < 0 && (n = trace_of(native[i] - (i > 0), &T))) { ok = 1; at = native[i] - (i > 0); }
			}
			if (!at && (ok = trace_at(n = (TraceNo)vs, &T))) {
				uptr s = REG(RSP) & ~(uptr)7, end = s + 65536, v;
				while (!at && (v = stack_word(&s, end))) if (in_trace(&T, v - 1)) at = v - 1;
			}
		}
		{
			TValue fn;
			trace_base_func = peek(&fn, base - 2, sizeof(fn)) ? (void *)gcval(&fn) : NULL;
		}
		if (ok) pc = out_trace(n, &T, at);
		else { out("  trace "); out_d(vs); out(" is not there any more\n"); }
	}
	if (!here) out("  (another thread than the one that crashed: this may have been changing)\n");
	out(in_code ? "  Lua stack below it (values may be older than those in the registers):\n" : "  Lua stack:\n");
	out_stack(L, &C, base, pc, in_code);
	if (L != main) {
		out("  that was coroutine "); out_x((uptr)L); out("; the main one:\n");
		if (M.cframe) out_stack(main, &M, M.base, NULL, 0); else out("  (not running)\n");
	}
}

static crash_state states[2 * MAX_STATES];
static int state_count, state_at;

static void find_states(void)
{
	int i, n;
	state_count = 0;
	for (i = 0; i < MAX_STATES; i++) if (own_states[i].L) states[state_count++] = own_states[i];
	memset(states + state_count, 0, MAX_STATES * sizeof(states[0]));
	n = lua_table.states ? lua_table.states(lua_table.user, states + state_count, MAX_STATES) : 0;
	if (n > MAX_STATES) n = MAX_STATES;
	for (i = n, n = state_count; i > 0; i--, n++) if (states[n].L) states[state_count++] = states[n];
	for (i = 0; i < state_count; i++) if (!states[i].tid) states[i].tid = home_tid;
	for (i = 1; i < state_count; i++) if (states[i].tid == c_tid && states[0].tid != c_tid) {	/* the one that crashed first */
		crash_state t = states[0];
		states[0] = states[i];
		states[i] = t;
	}
}

static void write_state(void)
{
	char realm[24] = "";
	if (states[state_at].realm) peek(realm, states[state_at].realm, sizeof(realm) - 1);
	out_state(states[state_at].L, realm, states[state_at].tid);
}

/* -- The rest of the report ------------------------------------------------ */

static void write_notes(void)
{
	unsigned end = atomic_load(&note_next), i;
	uint64_t t = now_ns();
	for (i = end > NOTES ? end - NOTES : 0; i != end; i++) {
		note *n = &notes[i % NOTES];
		uint64_t us;
		if (atomic_load(&n->seq) != i + 1) continue;
		us = t > n->ns ? (t - n->ns) / 1000 : 0;
		out_c('-'); out_u(us / 1000000); out_c('.'); out_0((unsigned)(us % 1000000), 6); out(" s  ");
		if (n->tid != home_tid) { out("[thread "); out_d(n->tid); out("] "); }
		out_text(n->kind, sizeof(n->kind)); out(": "); out_text(n->text, sizeof(n->text)); out_c('\n');
	}
	if (!end) out("(none)\n");
}

static void write_versions(void)
{
	if (versions[0]) { out_text(versions, sizeof(versions)); out_c('\n'); }
	out(LUAJIT_VERSION "\n");
	out(system_text);
}

static void write_modules(void)
{
	int i;
	out("(addr2line -Cfe FILE OFFSET names a place of the native stack, c++filt a C++ name)\n");
	for (i = 0; i < mod_count; i++) {
		int k, code = 0;
		for (k = 0; k < region_count && !code; k++) code = regions[k].mod == i;
		if (!code) continue;
		out_hex(mods[i].start, 12); out_c('-'); out_hex(mods[i].end, 12); out("  ");
		out_text(paths + mods[i].path, 1024);
		out_c('\n');
	}
}

static int live_count;

static void open_report(void)
{
	static const char *const latest = "latest.txt";
	static char link_path[1200];
	unsigned p[6], v, i, div;
	struct timespec t;
	char name[64], *s = name;
	const char *kind = c_sig == SIGUSR2 ? "report-" : "crash-";
	size_t n;
	out_len = out_total = 0;
	out_fd = 2;
	report_path[0] = 0;
	if (!folder[0]) return;
	clock_gettime(CLOCK_REALTIME, &t);
	date_parts(t.tv_sec, p);
	while (*kind) *s++ = *kind++;
	for (i = 0; i < 6; i++) {
		if (i == 3) *s++ = '-';
		for (div = i ? 10 : 1000; div; div /= 10) *s++ = (char)('0' + p[i] / div % 10);
	}
	*s++ = '-';
	for (v = (unsigned)getpid(), div = 1; v / div > 9; div *= 10) {}
	for (; div; div /= 10) *s++ = (char)('0' + v / div % 10);
	if (c_sig == SIGUSR2) { *s++ = '-'; *s++ = (char)('a' + live_count % 26); }
	memcpy(s, ".txt", 5);
	n = strlen(folder);
	memcpy(report_path, folder, n);
	report_path[n++] = '/';
	memcpy(report_path + n, name, strlen(name) + 1);
	/* Only for the user himself: values of Lua variables are in it. */
	out_fd = open(report_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
	if (out_fd < 0) { out_fd = 2; report_path[0] = 0; return; }
	memcpy(link_path, folder, n - 1);
	link_path[n - 1] = '/';
	memcpy(link_path + n, latest, strlen(latest) + 1);
	unlink(link_path);
	if (symlink(name, link_path)) {}
}

static void write_report(void)
{
	open_report();
	native_count = 0;
	read_maps();
	section(NULL, write_head);
	section(NULL, collect_native);
	section("native stack", write_native);
	section("Lua", find_states);
	if (!state_count) { out("(no state known)\n"); flush(); }
	for (state_at = 0; state_at < state_count; state_at++) section(NULL, write_state);
	section("what happened before", write_notes);
	section("registers", write_registers);
	section("versions", write_versions);
	section("modules", write_modules);
	if (out_total >= MAX_BYTES) { put_all(out_fd, "\n[cut off here]\n", 16); } else { out("\nend of the report\n"); flush(); }
	close_files();
	if (out_fd > 2) {
		fsync(out_fd);
		close(out_fd);
		put_all(2, "mesta: ", 7);
		put_all(2, c_sig == SIGUSR2 ? "report: " : "crash report: ", c_sig == SIGUSR2 ? 8 : 14);
		put_all(2, report_path, strlen(report_path));
		put_all(2, "\n", 1);
	}
	out_fd = -1;
}

/* -- Signals --------------------------------------------------------------- */

static const int fatal[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT };
#define FATAL	((int)(sizeof(fatal) / sizeof(fatal[0])))
static struct sigaction before[NSIG];
static char have_before[NSIG], passed[NSIG];
static atomic_int fatal_done;

/* Hands the signal to whoever was there before us. We do not call that handler but put it in place and return: the
   instruction faults again and the handler (or the core dump) sees the real place, on the stack it expects. A signal
   that was sent has to be sent again for that; it waits until we have returned. */
static void pass_on(int sig, siginfo_t *info)
{
	struct sigaction dfl;
	memset(&dfl, 0, sizeof(dfl));
	dfl.sa_handler = SIG_DFL;
	if (passed[sig] || !have_before[sig]) sigaction(sig, &dfl, NULL);	/* it has called us back */
	else { passed[sig] = 1; sigaction(sig, &before[sig], NULL); }
	if (info->si_code <= 0) {
		sigset_t s;
		sigemptyset(&s);
		sigaddset(&s, sig);
		sigprocmask(SIG_BLOCK, &s, NULL);
		if (syscall(SYS_rt_tgsigqueueinfo, getpid(), my_tid(), sig, info)) syscall(SYS_tgkill, getpid(), my_tid(), sig);
	}
}

static void unblock_usr2(void)
{
	sigset_t s;
	sigemptyset(&s);
	sigaddset(&s, SIGUSR2);
	sigprocmask(SIG_UNBLOCK, &s, NULL);
}

static void take(int sig, siginfo_t *info, void *uc, int tid)
{
	c_sig = sig;
	c_info = *info;
	c_uc = uc;
	c_tid = tid;
}

static void on_fatal(int sig, siginfo_t *info, void *uc)
{
	int saved = errno, tid = my_tid(), i;
	if (atomic_load(&reporter) == tid) {	/* our own report has crashed */
		if (guard_on) {
			guard_on = 0;
			guard_addr = info->si_code > 0 ? (uptr)info->si_addr : 0;
			siglongjmp(guard, sig);
		}
		pass_on(sig, info);
		return;
	}
	if (filter && filter(sig, info, uc)) { errno = saved; return; }
	for (i = 0; !atomic_load(&fatal_done) && i < 1500; i++) {	/* another thread may be at it: up to 15 s */
		int none = 0;
		struct timespec t = { 0, 10000000 };
		if (atomic_compare_exchange_strong(&reporter, &none, tid)) {
			if (!atomic_load(&fatal_done)) {
				take(sig, info, uc, tid);
				c_reason = NULL;
				unblock_usr2();
				write_report();
				atomic_store(&fatal_done, 1);
			}
			atomic_store(&reporter, 0);
			break;
		}
		nanosleep(&t, NULL);
	}
	pass_on(sig, info);
	errno = saved;
}

static const char *volatile ask_reason;
static volatile int ask_tid;
static uint64_t live_last;
static volatile int live_ok;

static void on_report(int sig, siginfo_t *info, void *uc)
{
	int saved = errno, tid = my_tid(), none = 0;
	uint64_t t = now_ns();
	if (info->si_code == SI_TIMER && info->si_value.sival_ptr == &timer_mark) {
		if (atomic_load(&reporter) == tid && guard_on) { guard_on = 0; siglongjmp(guard, -1); }
		return;
	}
	if (tid != home_tid && tid != ask_tid && syscall(SYS_tgkill, getpid(), home_tid, sig) == 0) { errno = saved; return; }
	if (live_count < MAX_LIVE && (!live_last || t - live_last > 1000000000u) && !atomic_load(&fatal_done) &&
		atomic_compare_exchange_strong(&reporter, &none, tid)) {
		take(sig, info, uc, tid);
		c_reason = tid == ask_tid ? ask_reason : NULL;
		write_report();
		live_count++;
		live_last = now_ns();
		live_ok = 1;
		atomic_store(&reporter, 0);
	}
	errno = saved;
}

const char *crash_report(const char *reason)
{
	if (!have_before[SIGUSR2]) return NULL;
	live_ok = 0;
	ask_reason = reason;
	ask_tid = my_tid();
	unblock_usr2();
	syscall(SYS_tgkill, getpid(), ask_tid, SIGUSR2);
	ask_tid = 0;
	ask_reason = NULL;
	return live_ok && report_path[0] ? report_path : NULL;
}

static __thread void *thread_stack;

int crash_thread(void)
{
	stack_t old, new;
	char *p;
	if (sigaltstack(NULL, &old) == 0 && !(old.ss_flags & SS_DISABLE) && old.ss_size >= ALT_STACK) return 1;
	p = mmap(NULL, ALT_STACK + 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
	if (p == MAP_FAILED) return 0;
	mprotect(p, 4096, PROT_NONE);
	memset(&new, 0, sizeof(new));
	new.ss_sp = p + 4096;
	new.ss_size = ALT_STACK;
	if (sigaltstack(&new, NULL) == 0) { thread_stack = new.ss_sp; return 1; }
	munmap(p, ALT_STACK + 4096);
	return 0;
}

void crash_thread_end(void)
{
	stack_t old, none;
	if (!thread_stack || sigaltstack(NULL, &old) || old.ss_sp != thread_stack) return;
	memset(&none, 0, sizeof(none));
	none.ss_flags = SS_DISABLE;
	if (sigaltstack(&none, NULL) == 0) munmap((char *)thread_stack - 4096, ALT_STACK + 4096);
	thread_stack = NULL;
}

static _Unwind_Reason_Code no_frame(struct _Unwind_Context *ctx, void *arg)
{
	(void)ctx; (void)arg;
	return _URC_END_OF_STACK;
}

static int is_ours(const struct sigaction *a)
{
	return (a->sa_flags & SA_SIGINFO) && (a->sa_sigaction == on_fatal || a->sa_sigaction == on_report);
}

static int hook(int sig, void (*fn)(int, siginfo_t *, void *), int flags)
{
	struct sigaction a, old;
	if (sigaction(sig, NULL, &old)) return 0;
	if (is_ours(&old)) return 1;
	memset(&a, 0, sizeof(a));
	a.sa_sigaction = fn;
	sigemptyset(&a.sa_mask);
	a.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_NODEFER | flags;
	before[sig] = old;	/* first: the signal may come at once */
	have_before[sig] = 1;
	passed[sig] = 0;
	return sigaction(sig, &a, NULL) == 0;
}

int crash_install(void)
{
	struct utsname u;
	time_t t = time(NULL);
	struct tm tm;
	char exe[256];
	ssize_t n;
	int i;
	home_tid = my_tid();
	if (localtime_r(&t, &tm)) zone_offset = tm.tm_gmtoff;
	if (mem_fd < 0) mem_fd = open("/proc/self/mem", O_RDONLY | O_CLOEXEC);
	memset(&u, 0, sizeof(u));
	uname(&u);
	n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
	exe[n > 0 ? n : 0] = 0;
	system_text[0] = 0;
	{
		const char *part[] = { "glibc ", gnu_get_libc_version(), ", ", u.sysname, " ", u.release, "\n", exe, "\n" };
		size_t used = 0;
		for (i = 0; i < 9; i++) {
			copy_text(system_text + used, part[i], sizeof(system_text) - used);
			used += strlen(system_text + used);
		}
	}
	_Unwind_Backtrace(no_frame, NULL);	/* loads what it needs now, not in the handler */
	if (!crash_thread()) return 0;
	for (i = 0; i < FATAL; i++) if (!hook(fatal[i], on_fatal, 0)) return 0;
	return hook(SIGUSR2, on_report, SA_RESTART);
}

void crash_uninstall(void)
{
	int i, covered = 0;
	for (i = 0; i <= FATAL; i++) {
		int sig = i < FATAL ? fatal[i] : SIGUSR2;
		struct sigaction a;
		if (!have_before[sig] || sigaction(sig, NULL, &a)) continue;
		if (is_ours(&a)) { sigaction(sig, &before[sig], NULL); have_before[sig] = 0; }
		else covered = 1;
	}
	/* Someone on top of us may still call us: then this library must never be unloaded. */
	if (covered) {
		Dl_info d;
		if (dladdr((void *)on_fatal, &d) && d.dli_fname) dlopen(d.dli_fname, RTLD_NOW | RTLD_NOLOAD | RTLD_NODELETE);
	}
}

/* -- The folder ------------------------------------------------------------ */

/* Exactly the names open_report makes; nothing else is ever deleted. */
static int is_report(const char *name, const char *kind)
{
	size_t n = strlen(kind), len = strlen(name), i;
	if (len < n + 20 || strncmp(name, kind, n) || strcmp(name + len - 4, ".txt")) return 0;
	for (i = 0; i < 15; i++) if (i == 8 ? name[n + i] != '-' : (name[n + i] < '0' || name[n + i] > '9')) return 0;
	return name[n + 15] == '-';
}

static int by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

static void prune(const char *kind)
{
	char **names = NULL;
	size_t count = 0, i;
	struct dirent *e;
	DIR *d = opendir(folder);
	if (!d) return;
	while ((e = readdir(d))) {
		char **more;
		if (!is_report(e->d_name, kind)) continue;
		if (!(more = realloc(names, (count + 1) * sizeof(*names)))) break;
		names = more;
		if (!(names[count] = strdup(e->d_name))) break;
		count++;
	}
	if (count) qsort(names, count, sizeof(*names), by_name);
	for (i = 0; i < count; i++) {
		if (i + (size_t)keep_files < count) unlinkat(dirfd(d), names[i], 0);
		free(names[i]);
	}
	free(names);
	closedir(d);
}

int crash_set_folder(const char *path, int keep)
{
	size_t n = path ? strlen(path) : 0, i;
	char t[sizeof(folder)];
	folder[0] = 0;
	if (!n) return 1;
	if (path[0] != '/' || n >= sizeof(folder)) { errno = EINVAL; return 0; }
	memcpy(t, path, n + 1);
	while (n > 1 && t[n - 1] == '/') t[--n] = 0;
	for (i = 1; i <= n; i++) if (t[i] == '/' || !t[i]) {
		char c = t[i];
		t[i] = 0;
		if (mkdir(t, 0755) && errno != EEXIST) return 0;
		t[i] = c;
	}
	if (access(t, W_OK | X_OK)) return 0;
	keep_files = keep > 0 ? keep : 20;
	memcpy(folder, t, n + 1);
	prune("crash-");
	prune("report-");
	return 1;
}
