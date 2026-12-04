/*
 * tarkin-gpu-probe — the eight steps of the vendor-Mali path, each reported
 * separately, so a partial success cannot be read as a total one.
 *
 * Adapted from zoan37/lenovo-slim3-chromebook-omarchy, bringup/mali-probe.c,
 * commit 27ba99f3, MIT. Copyright (c) 2026 zoan37.
 * See vendor/mali-reference/LICENSES/ and docs/REFERENCE-PROJECT-AUDIT.md.
 *
 * WHAT IT ADDS OVER THE ORIGINAL
 *   The original printed EGL/GLES facts and one PASS for the DMA-BUF loop. This
 *   one numbers the steps the way the project's documentation numbers them, and
 *   marks a step FAILED / ABSENT / SKIPPED rather than folding "the node is not
 *   there" into "the test failed". The distinction matters here: on a ChromeOS
 *   kernel a missing render node is expected and is not a fault, while a missing
 *   /dev/mali0 is.
 *
 *   --json prints the same findings as one object, for the test suite and for
 *   tarkin-hwinfo-style consumption.
 *
 * EXIT CODES -- deliberately more than "ok/failed".
 *   A single 0 would let "GLES rendered" stand in for "a compositor can use
 *   this", which is the conflation this whole project keeps having to undo.
 *   0  the vendor GPU rendered AND dma-buf was verified: the compositor path is
 *      proven as far as a probe can prove it
 *   1  a step failed (including: the renderer was software)
 *   2  libmali is absent, so nothing was attempted (a skip, not a failure)
 *   3  GLES rendered on the vendor GPU, but there was no DRM card to test
 *      dma-buf on, so scanout is UNVERIFIED
 *   4  GLES and dma-buf are fine, but the driver exposes no device/GBM
 *      platform, so a wlroots compositor needs the LD_PRELOAD shim
 *   77 no GPU path on this machine (no /dev/mali0)
 *
 * WHY THERE IS NO -lEGL ON THE LINK LINE
 *   A probe linked against libEGL would bind whatever the loader resolves --
 *   on a system with Mesa installed, that is Mesa, and the probe would report a
 *   perfectly healthy EGL and never touch libmali. It also could not report
 *   "libmali is absent", because on such a system libEGL exists. So the probe
 *   has NO link-time dependency: it dlopens libmali, and every entry point comes
 *   from dlsym on that handle. If libmali is not there, step 3 says so and the
 *   exit code is 2. Mesa is never in the picture.
 *
 * Build: cc -O2 -o tarkin-gpu-probe tarkin-gpu-probe.c -ldl -ldrm
 * Run:   LD_LIBRARY_PATH=<vendor libdir> ./tarkin-gpu-probe [--json] [frames]
 */
#define EGL_EGLEXT_PROTOTYPES 1
#define GL_GLEXT_PROTOTYPES 1
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <stddef.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdarg.h>
#include <errno.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <glob.h>

#define MAXSTEP 8
static int json;

struct step {
	int n;
	const char *name;
	const char *state;      /* PASS FAILED ABSENT SKIPPED */
	char detail[512];
};


/* ---- explicit binding ---------------------------------------------------
 * Every EGL/GLES entry point the probe uses, resolved from the libmali handle.
 * The names match the real symbols; nothing goes through the loader's global
 * namespace, so a system libEGL cannot answer any of these by accident.
 */
static void *mali;

typedef const char *(*p_eglQueryString)(EGLDisplay, EGLint);
typedef EGLDisplay (*p_eglGetDisplay)(EGLNativeDisplayType);
typedef EGLBoolean (*p_eglInitialize)(EGLDisplay, EGLint *, EGLint *);
typedef EGLint (*p_eglGetError)(void);
typedef EGLBoolean (*p_eglBindAPI)(EGLenum);
typedef EGLContext (*p_eglCreateContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint *);
typedef EGLBoolean (*p_eglMakeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext);
typedef EGLBoolean (*p_eglChooseConfig)(EGLDisplay, const EGLint *, EGLConfig *, EGLint, EGLint *);
typedef EGLImageKHR (*p_eglCreateImageKHR)(EGLDisplay, EGLContext, EGLenum, EGLClientBuffer, const EGLint *);
typedef const unsigned char *(*p_glGetString)(GLenum);
typedef GLenum (*p_glGetError)(void);
typedef void (*p_glGenTextures)(GLsizei, GLuint *);
typedef void (*p_glBindTexture)(GLenum, GLuint);
typedef void (*p_glTexImage2D)(GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum, const void *);
typedef void (*p_glGenFramebuffers)(GLsizei, GLuint *);
typedef void (*p_glBindFramebuffer)(GLenum, GLuint);
typedef void (*p_glFramebufferTexture2D)(GLenum, GLenum, GLenum, GLuint, GLint);
typedef GLenum (*p_glCheckFramebufferStatus)(GLenum);
typedef void (*p_glClearColor)(GLfloat, GLfloat, GLfloat, GLfloat);
typedef void (*p_glClear)(GLbitfield);
typedef void (*p_glReadPixels)(GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void *);
typedef void (*p_glGenRenderbuffers)(GLsizei, GLuint *);
typedef void (*p_glBindRenderbuffer)(GLenum, GLuint);
typedef void (*p_glEGLImageTargetRenderbufferStorageOES)(GLenum, void *);
typedef void (*p_glFramebufferRenderbuffer)(GLenum, GLenum, GLenum, GLuint);
typedef void (*p_glViewport)(GLint, GLint, GLsizei, GLsizei);
typedef void (*p_glFinish)(void);

static p_eglQueryString EGL_QueryString;
static p_eglGetDisplay EGL_GetDisplay;
static p_eglInitialize EGL_Initialize;
static p_eglGetError EGL_GetError;
static p_eglBindAPI EGL_BindAPI;
static p_eglCreateContext EGL_CreateContext;
static p_eglMakeCurrent EGL_MakeCurrent;
static p_eglChooseConfig EGL_ChooseConfig;
static p_eglCreateImageKHR EGL_CreateImageKHR;
static p_glGetString GL_GetString;
static p_glGetError GL_GetError;
static p_glGenTextures GL_GenTextures;
static p_glBindTexture GL_BindTexture;
static p_glTexImage2D GL_TexImage2D;
static p_glGenFramebuffers GL_GenFramebuffers;
static p_glBindFramebuffer GL_BindFramebuffer;
static p_glFramebufferTexture2D GL_FramebufferTexture2D;
static p_glCheckFramebufferStatus GL_CheckFramebufferStatus;
static p_glClearColor GL_ClearColor;
static p_glClear GL_Clear;
static p_glReadPixels GL_ReadPixels;
static p_glGenRenderbuffers GL_GenRenderbuffers;
static p_glBindRenderbuffer GL_BindRenderbuffer;
static p_glEGLImageTargetRenderbufferStorageOES GL_EGLImageTargetRenderbufferStorageOES;
static p_glFramebufferRenderbuffer GL_FramebufferRenderbuffer;
static p_glViewport GL_Viewport;
static p_glFinish GL_Finish;

/* Which EGL entry points are required for the steps that follow. libmali
 * exports EGL 1.5 directly, so dlsym works; if a build hides some behind
 * eglGetProcAddress we fall back to that. */
static void *sym(const char *name)
{
	return dlsym(mali, name);
}

static void *sym_egl(const char *name)
{
	void *p = dlsym(mali, name);
	if (!p) {
		/* eglGetProcAddress is itself an EGL entry point */
		typedef void *(*gp)(const char *);
		gp f = (gp)dlsym(mali, "eglGetProcAddress");
		if (f) p = f(name);
	}
	return p;
}

static int bind_mali(void)
{
	EGL_QueryString = (p_eglQueryString)sym("eglQueryString");
	EGL_GetDisplay = (p_eglGetDisplay)sym("eglGetDisplay");
	EGL_Initialize = (p_eglInitialize)sym("eglInitialize");
	EGL_GetError = (p_eglGetError)sym("eglGetError");
	EGL_BindAPI = (p_eglBindAPI)sym("eglBindAPI");
	EGL_CreateContext = (p_eglCreateContext)sym("eglCreateContext");
	EGL_MakeCurrent = (p_eglMakeCurrent)sym("eglMakeCurrent");
	EGL_ChooseConfig = (p_eglChooseConfig)sym("eglChooseConfig");
	EGL_CreateImageKHR = (p_eglCreateImageKHR)sym_egl("eglCreateImageKHR");

	GL_GetString = (p_glGetString)sym("glGetString");
	GL_GetError = (p_glGetError)sym("glGetError");
	GL_GenTextures = (p_glGenTextures)sym("glGenTextures");
	GL_BindTexture = (p_glBindTexture)sym("glBindTexture");
	GL_TexImage2D = (p_glTexImage2D)sym("glTexImage2D");
	GL_GenFramebuffers = (p_glGenFramebuffers)sym("glGenFramebuffers");
	GL_BindFramebuffer = (p_glBindFramebuffer)sym("glBindFramebuffer");
	GL_FramebufferTexture2D = (p_glFramebufferTexture2D)sym("glFramebufferTexture2D");
	GL_CheckFramebufferStatus = (p_glCheckFramebufferStatus)sym("glCheckFramebufferStatus");
	GL_ClearColor = (p_glClearColor)sym("glClearColor");
	GL_Clear = (p_glClear)sym("glClear");
	GL_ReadPixels = (p_glReadPixels)sym("glReadPixels");
	GL_GenRenderbuffers = (p_glGenRenderbuffers)sym("glGenRenderbuffers");
	GL_BindRenderbuffer = (p_glBindRenderbuffer)sym("glBindRenderbuffer");
	GL_EGLImageTargetRenderbufferStorageOES = (p_glEGLImageTargetRenderbufferStorageOES)
		sym_egl("glEGLImageTargetRenderbufferStorageOES");
	GL_FramebufferRenderbuffer = (p_glFramebufferRenderbuffer)sym("glFramebufferRenderbuffer");
	GL_Viewport = (p_glViewport)sym("glViewport");
	GL_Finish = (p_glFinish)sym("glFinish");

	return EGL_QueryString && EGL_GetDisplay && EGL_Initialize && EGL_GetError &&
	       GL_GetString && GL_GetError;
}

static struct step steps[MAXSTEP];
static int nsteps;

static void note(int n, const char *name, const char *state, const char *fmt, ...)
{
	struct step *s = &steps[nsteps++];
	va_list ap;
	va_start(ap, fmt);
	s->n = n;
	s->name = name;
	s->state = state;
	vsnprintf(s->detail, sizeof s->detail, fmt, ap);
	va_end(ap);
	if (!json) printf("  %-2d %-34s %-8s %s\n", n, name, state, s->detail);
}

static double now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static const char *first_glob(const char *pat)
{
	static char buf[256];
	glob_t g;
	const char *r = NULL;
	if (glob(pat, 0, NULL, &g) == 0) {
		if (g.gl_pathc > 0) { snprintf(buf, sizeof buf, "%s", g.gl_pathv[0]); r = buf; }
		globfree(&g);
	}
	return r;
}

int main(int argc, char **argv)
{
	int frames = 100, i;
	const char *ce;
	EGLDisplay dpy;
	EGLint maj, min;
	EGLContext ctx = EGL_NO_CONTEXT;
	EGLint dma_caps = 0;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--json")) json = 1;
		else if (atoi(argv[i]) > 0) frames = atoi(argv[i]);
	}

	if (!json) printf("== vendor Mali path (libmali on KBase)\n");

	/* 1. KBase: the kernel side. */
	if (access("/dev/mali0", F_OK) != 0) {
		note(1, "kbase device (/dev/mali0)", "ABSENT",
		     "no /dev/mali0: this kernel has no Mali KBase driver");
		/* Nothing else can work; say so once, then stop. */
		goto report;
	}
	note(1, "kbase device (/dev/mali0)", "PASS", "present");

	/* 2. DRM nodes, reported as facts and never confused with step 1. */
	{
		const char *render = getenv("TARKIN_DRM_RENDER");
		if (!render || !*render) render = first_glob("/dev/dri/renderD*");
		note(2, "drm render node", render ? "PRESENT" : "ABSENT",
		     render ? "%s" : "none; normal for KBase, which is not a DRM 3D driver");
	}

	/* 3. The vendor library, loaded through dlopen so a failure names itself. */
	{
		mali = dlopen("libmali.so.0", RTLD_NOW | RTLD_GLOBAL);
		if (!mali) mali = dlopen("libmali.so.0.54.1", RTLD_NOW | RTLD_GLOBAL);
		if (!mali) {
			note(3, "vendor library (libmali)", "ABSENT", "%s", dlerror());
			goto report;
		}
		if (!bind_mali()) {
			note(3, "vendor library (libmali)", "FAILED",
			     "loaded, but its EGL/GLES symbols are not resolvable");
			goto report;
		}
		note(3, "vendor library (libmali)", "PASS",
		     "dlopen + explicit symbol binding succeeded");
	}

	/* 4. EGL initialisation. */
	ce = EGL_QueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
	dpy = EGL_GetDisplay(EGL_DEFAULT_DISPLAY);
	if (dpy == EGL_NO_DISPLAY || !EGL_Initialize(dpy, &maj, &min)) {
		note(4, "egl initialise", "FAILED", "eglGetError=0x%x", EGL_GetError());
		goto report;
	}
	note(4, "egl initialise", "PASS", "EGL %d.%d vendor=%s", maj, min,
	     EGL_QueryString(dpy, EGL_VENDOR) ? EGL_QueryString(dpy, EGL_VENDOR) : "?");
	if (ce && strstr(ce, "EGL_EXT_image_dma_buf_import")) dma_caps = 1;
	if (ce) {
		const char *p = strstr(ce, "EGL_EXT_image_dma_buf_import");
		/* modifiers are a separate extension and a separate risk */
		if (p && strstr(ce, "EGL_EXT_image_dma_buf_import_modifiers")) dma_caps = 2;
	}

	/* 5. GLES context and renderer string. */
	EGL_BindAPI(EGL_OPENGL_ES_API);
	{
		EGLint cattr[] = {EGL_CONTEXT_MAJOR_VERSION, 3, EGL_NONE};
		ctx = EGL_CreateContext(dpy, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, cattr);
		if (ctx == EGL_NO_CONTEXT) {
			EGLint ca[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_NONE}, n;
			EGLConfig cfg;
			EGL_ChooseConfig(dpy, ca, &cfg, 1, &n);
			ctx = EGL_CreateContext(dpy, cfg, EGL_NO_CONTEXT, cattr);
		}
		if (ctx == EGL_NO_CONTEXT ||
		    !EGL_MakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx)) {
			note(5, "gles context", "FAILED", "eglGetError=0x%x", EGL_GetError());
			goto report;
		}
	}
	{
		const char *r = (const char *)GL_GetString(GL_RENDERER);
		const char *v = (const char *)GL_GetString(GL_VERSION);
		/* A software renderer here means the vendor stack did not take over.
		 * Say it, rather than reporting a green step. */
		int soft = r && (strstr(r, "llvmpipe") || strstr(r, "softpipe") ||
		                 strstr(r, "swrast"));
		note(5, "gles context + renderer", soft ? "FAILED" : "PASS",
		     "GL_RENDERER=%s GL_VERSION=%s%s", r ? r : "?", v ? v : "?",
		     soft ? " (software renderer: not the vendor stack)" : "");
		if (soft) goto report;
	}

	/* 6. Framebuffer clear and read-back. */
	{
		GLuint tex = 0, fbo = 0;
		uint8_t px[4] = {0};
		GL_GenTextures(1, &tex);
		GL_BindTexture(GL_TEXTURE_2D, tex);
		GL_TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 256, 256, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
		GL_GenFramebuffers(1, &fbo);
		GL_BindFramebuffer(GL_FRAMEBUFFER, fbo);
		GL_FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
		if (GL_CheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
			note(6, "framebuffer read-back", "FAILED", "incomplete FBO");
			goto report;
		}
		GL_ClearColor(0.0f, 1.0f, 0.0f, 1.0f);
		GL_Clear(GL_COLOR_BUFFER_BIT);
		GL_ReadPixels(10, 10, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
		/* green, red==0: the original checked these two bytes and so do we */
		if (px[1] == 255 && px[0] == 0)
			note(6, "framebuffer read-back", "PASS", "read %u %u %u %u", px[0], px[1], px[2], px[3]);
		else
			note(6, "framebuffer read-back", "FAILED", "read %u %u %u %u", px[0], px[1], px[2], px[3]);
	}

	/* 7. DMA-BUF: a DRM dumb buffer exported with PRIME and rendered into. */
	{
		const char *card = getenv("TARKIN_DRM_PRIMARY");
		if (!card || !*card) card = first_glob("/dev/dri/card*");
		int drm = card ? open(card, O_RDWR | O_CLOEXEC) : -1;
		if (drm < 0) {
			note(7, "dma-buf render target", "SKIPPED",
			     "no DRM card node to create a dumb buffer on");
		} else if (!dma_caps) {
			note(7, "dma-buf render target", "SKIPPED",
			     "the driver exports no EGL_EXT_image_dma_buf_import");
			close(drm);
		} else {
			struct drm_mode_create_dumb cd = {.width = 1920, .height = 1200, .bpp = 32};
			struct drm_prime_handle ph = {0};
			struct drm_mode_map_dumb md = {0};
			EGLint iattr[24];
			EGLImageKHR img;
			GLuint rb, fbo2;
			int ok = 0;

			if (ioctl(drm, DRM_IOCTL_MODE_CREATE_DUMB, &cd) != 0) {
				note(7, "dma-buf render target", "FAILED", "CREATE_DUMB: %s", strerror(errno));
			} else {
				ph.handle = cd.handle;
#ifndef DRM_CLOEXEC
#define DRM_CLOEXEC 1
#endif
#ifndef DRM_RDWR
#define DRM_RDWR 2
#endif
				ph.flags = DRM_CLOEXEC | DRM_RDWR;
				if (ioctl(drm, DRM_IOCTL_PRIME_HANDLE_TO_FD, &ph) != 0) {
					note(7, "dma-buf render target", "FAILED", "PRIME_HANDLE_TO_FD: %s", strerror(errno));
				} else {
					int n = 0;
					iattr[n++] = EGL_WIDTH; iattr[n++] = 1920;
					iattr[n++] = EGL_HEIGHT; iattr[n++] = 1200;
					iattr[n++] = EGL_LINUX_DRM_FOURCC_EXT; iattr[n++] = DRM_FORMAT_XRGB8888;
					iattr[n++] = EGL_DMA_BUF_PLANE0_FD_EXT; iattr[n++] = ph.fd;
					iattr[n++] = EGL_DMA_BUF_PLANE0_OFFSET_EXT; iattr[n++] = 0;
					iattr[n++] = EGL_DMA_BUF_PLANE0_PITCH_EXT; iattr[n++] = (EGLint)cd.pitch;
					iattr[n++] = EGL_NONE;
					img = EGL_CreateImageKHR(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, iattr);
					if (img == EGL_NO_IMAGE_KHR) {
						note(7, "dma-buf render target", "FAILED",
						     "eglCreateImageKHR: 0x%x", EGL_GetError());
					} else {
						GL_GenRenderbuffers(1, &rb);
						GL_BindRenderbuffer(GL_RENDERBUFFER, rb);
						GL_EGLImageTargetRenderbufferStorageOES(GL_RENDERBUFFER, img);
						GL_GenFramebuffers(1, &fbo2);
						GL_BindFramebuffer(GL_FRAMEBUFFER, fbo2);
						GL_FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
						                          GL_RENDERBUFFER, rb);
						md.handle = cd.handle;
						if (GL_CheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
							note(7, "dma-buf render target", "FAILED", "dma-buf FBO incomplete");
						} else if (ioctl(drm, DRM_IOCTL_MODE_MAP_DUMB, &md) != 0) {
							note(7, "dma-buf render target", "FAILED", "MAP_DUMB: %s", strerror(errno));
						} else {
							uint32_t *map = mmap(NULL, cd.size, PROT_READ, MAP_SHARED, drm, md.offset);
							if (map == MAP_FAILED) {
								note(7, "dma-buf render target", "FAILED", "mmap: %s", strerror(errno));
							} else {
								int bad = 0, f;
								double t0 = now_ms();
								GL_Viewport(0, 0, 1920, 1200);
								for (f = 0; f < frames; f++) {
									float r = (f % 3 == 0), g = (f % 3 == 1), b = (f % 3 == 2);
									uint32_t want, got;
									GL_ClearColor(r, g, b, 1.0f);
									GL_Clear(GL_COLOR_BUFFER_BIT);
									GL_Finish();
									want = (r ? 0xff0000u : 0u) | (g ? 0x00ff00u : 0u) | (b ? 0x0000ffu : 0u);
									got = map[(600 * cd.pitch / 4) + 960] & 0xffffffu;
									if (got != want) bad++;
								}
								{
									double dt = now_ms() - t0;
									ok = bad == 0;
									note(7, "dma-buf render target", ok ? "PASS" : "FAILED",
									     "%d frames, %d bad, %.2f ms/frame", frames, bad, dt / frames);
								}
								munmap(map, cd.size);
							}
						}
					}
				}
			}
			close(drm);
		}
	}

	/* 8. Whether a compositor could use this, which is a different question
	 * from whether GLES works. Reported as the shim's own view. */
	{
		const char *ext = EGL_QueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
		int plat = ext && (strstr(ext, "EGL_EXT_platform_device") ||
		                   strstr(ext, "EGL_KHR_platform_gbm"));
		note(8, "compositor EGL platform", plat ? "PASS" : "ABSENT",
		     plat ? "a wlroots compositor can pick a display"
		          : "libmali offers no device/GBM platform; LD_PRELOAD the shim");
	}

report:
	if (json) {
		const char *codes[] = {"0","1","2","3","4","77"};
		int failed = 0, absent1 = 0, absent3 = 0, skipped7 = 0, absent8 = 0;
		int code = 0;
		const char *meaning;
		for (i = 0; i < nsteps; i++) {
			if (!strcmp(steps[i].state, "FAILED")) failed = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 1) absent1 = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 3) absent3 = 1;
			if (!strcmp(steps[i].state, "SKIPPED") && steps[i].n == 7) skipped7 = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 8) absent8 = 1;
		}
		if (failed) code = 1;
		else if (absent1) code = 77;
		else if (absent3) code = 2;
		else if (skipped7) code = 3;
		else if (absent8) code = 4;
		(void)codes;
		meaning = code == 0 ? "vendor gpu rendered and dma-buf verified"
		        : code == 1 ? "a step failed"
		        : code == 2 ? "libmali absent"
		        : code == 3 ? "rendered, but scanout unverified (no DRM card)"
		        : code == 4 ? "rendered, but a compositor needs the shim"
		        : "no kbase device";
		printf("{\"exit\":%d,\"meaning\":\"%s\",\"steps\":[", code, meaning);
		for (i = 0; i < nsteps; i++)
			printf("%s{\"n\":%d,\"name\":\"%s\",\"state\":\"%s\",\"detail\":\"%s\"}",
			       i ? "," : "", steps[i].n, steps[i].name, steps[i].state, steps[i].detail);
		printf("]}\n");
		return code;
	} else {
		int failed = 0, absent1 = 0, absent3 = 0, skipped7 = 0, absent8 = 0;
		printf("\n");
		for (i = 0; i < nsteps; i++) {
			if (!strcmp(steps[i].state, "FAILED")) failed = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 1) absent1 = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 3) absent3 = 1;
			if (!strcmp(steps[i].state, "SKIPPED") && steps[i].n == 7) skipped7 = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 8) absent8 = 1;
		}
		if (failed) { printf("verdict: a step failed\n"); return 1; }
		if (absent1) { printf("verdict: no KBase device; nothing to test\n"); return 77; }
		if (absent3) { printf("verdict: libmali absent; nothing was tested\n"); return 2; }
		if (skipped7) { printf("verdict: the vendor GPU rendered, but there was no DRM\n"
		                       "         card, so the scanout path is UNVERIFIED.\n"); return 3; }
		if (absent8) { printf("verdict: the vendor GPU rendered, but the driver offers no\n"
		                      "         device/GBM platform; a wlroots compositor needs\n"
		                      "         the LD_PRELOAD shim (tarkin-gpu-mali session).\n"); return 4; }
		printf("verdict: vendor GPU rendered and dma-buf verified (steps 1-8)\n");
		return 0;
	}
}
