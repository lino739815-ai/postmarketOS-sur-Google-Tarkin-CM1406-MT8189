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
 * EXIT CODES
 *   0  every step that this platform can offer passed
 *   1  a step that should have worked did not
 *   2  libmali is absent, so nothing was attempted (a skip, not a failure)
 *   77 no GPU path to test on this machine (no /dev/mali0)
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
		void *h = dlopen("libmali.so.0", RTLD_NOW | RTLD_GLOBAL);
		if (!h) h = dlopen("libmali.so.0.54.1", RTLD_NOW | RTLD_GLOBAL);
		if (!h) {
			note(3, "vendor library (libmali)", "ABSENT", "%s", dlerror());
			goto report;
		}
		note(3, "vendor library (libmali)", "PASS", "dlopen succeeded");
	}

	/* 4. EGL initialisation. */
	ce = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
	dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
	if (dpy == EGL_NO_DISPLAY || !eglInitialize(dpy, &maj, &min)) {
		note(4, "egl initialise", "FAILED", "eglGetError=0x%x", eglGetError());
		goto report;
	}
	note(4, "egl initialise", "PASS", "EGL %d.%d vendor=%s", maj, min,
	     eglQueryString(dpy, EGL_VENDOR) ? eglQueryString(dpy, EGL_VENDOR) : "?");
	if (ce && strstr(ce, "EGL_EXT_image_dma_buf_import")) dma_caps = 1;
	if (ce) {
		const char *p = strstr(ce, "EGL_EXT_image_dma_buf_import");
		/* modifiers are a separate extension and a separate risk */
		if (p && strstr(ce, "EGL_EXT_image_dma_buf_import_modifiers")) dma_caps = 2;
	}

	/* 5. GLES context and renderer string. */
	eglBindAPI(EGL_OPENGL_ES_API);
	{
		EGLint cattr[] = {EGL_CONTEXT_MAJOR_VERSION, 3, EGL_NONE};
		ctx = eglCreateContext(dpy, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, cattr);
		if (ctx == EGL_NO_CONTEXT) {
			EGLint ca[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_NONE}, n;
			EGLConfig cfg;
			eglChooseConfig(dpy, ca, &cfg, 1, &n);
			ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, cattr);
		}
		if (ctx == EGL_NO_CONTEXT ||
		    !eglMakeCurrent(dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, ctx)) {
			note(5, "gles context", "FAILED", "eglGetError=0x%x", eglGetError());
			goto report;
		}
	}
	{
		const char *r = (const char *)glGetString(GL_RENDERER);
		const char *v = (const char *)glGetString(GL_VERSION);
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
		glGenTextures(1, &tex);
		glBindTexture(GL_TEXTURE_2D, tex);
		glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 256, 256, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
		glGenFramebuffers(1, &fbo);
		glBindFramebuffer(GL_FRAMEBUFFER, fbo);
		glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
		if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
			note(6, "framebuffer read-back", "FAILED", "incomplete FBO");
			goto report;
		}
		glClearColor(0.0f, 1.0f, 0.0f, 1.0f);
		glClear(GL_COLOR_BUFFER_BIT);
		glReadPixels(10, 10, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, px);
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
					img = eglCreateImageKHR(dpy, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, iattr);
					if (img == EGL_NO_IMAGE_KHR) {
						note(7, "dma-buf render target", "FAILED",
						     "eglCreateImageKHR: 0x%x", eglGetError());
					} else {
						glGenRenderbuffers(1, &rb);
						glBindRenderbuffer(GL_RENDERBUFFER, rb);
						glEGLImageTargetRenderbufferStorageOES(GL_RENDERBUFFER, img);
						glGenFramebuffers(1, &fbo2);
						glBindFramebuffer(GL_FRAMEBUFFER, fbo2);
						glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
						                          GL_RENDERBUFFER, rb);
						md.handle = cd.handle;
						if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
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
								glViewport(0, 0, 1920, 1200);
								for (f = 0; f < frames; f++) {
									float r = (f % 3 == 0), g = (f % 3 == 1), b = (f % 3 == 2);
									uint32_t want, got;
									glClearColor(r, g, b, 1.0f);
									glClear(GL_COLOR_BUFFER_BIT);
									glFinish();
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
		const char *ext = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
		int plat = ext && (strstr(ext, "EGL_EXT_platform_device") ||
		                   strstr(ext, "EGL_KHR_platform_gbm"));
		note(8, "compositor EGL platform", plat ? "PASS" : "ABSENT",
		     plat ? "a wlroots compositor can pick a display"
		          : "libmali offers no device/GBM platform; LD_PRELOAD the shim");
	}

report:
	if (json) {
		printf("{\"steps\":[");
		for (i = 0; i < nsteps; i++)
			printf("%s{\"n\":%d,\"name\":\"%s\",\"state\":\"%s\",\"detail\":\"%s\"}",
			       i ? "," : "", steps[i].n, steps[i].name, steps[i].state, steps[i].detail);
		printf("]}\n");
	} else {
		printf("\n");
		for (i = 0; i < nsteps; i++)
			if (!strcmp(steps[i].state, "FAILED")) return 1;
		for (i = 0; i < nsteps; i++)
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 1) return 77;
		for (i = 0; i < nsteps; i++)
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 3) return 2;
	}
	{
		int failed = 0, absent1 = 0, absent3 = 0;
		for (i = 0; i < nsteps; i++) {
			if (!strcmp(steps[i].state, "FAILED")) failed = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 1) absent1 = 1;
			if (!strcmp(steps[i].state, "ABSENT") && steps[i].n == 3) absent3 = 1;
		}
		if (failed) return 1;
		if (absent1) return 77;
		if (absent3) return 2;
	}
	return 0;
}
