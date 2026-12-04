/*
 * tarkin-egl-shim — lets a KMS compositor run on ChromeOS's libmali.
 *
 * Adapted from zoan37/lenovo-slim3-chromebook-omarchy, bringup/egl-mali-shim.c,
 * commit 27ba99f3, MIT. Copyright (c) 2026 zoan37.
 * See vendor/mali-reference/LICENSES/ and docs/REFERENCE-PROJECT-AUDIT.md.
 *
 * WHY THIS EXISTS
 *   libmali offers only the EGL default display: no EXT_platform_device, no
 *   KHR_platform_gbm, no device enumeration. Hyprland and wlroots' Aquamarine
 *   ask for one of those before they will start, so the compositor refuses to
 *   run on a driver that is in fact perfectly capable of rendering.
 *   libmali *does* have surfaceless contexts and EXT_image_dma_buf_import,
 *   which is everything a KMS compositor needs.
 *
 * WHAT IT DOES, AND THE ONE PLACE IT DIFFERS FROM THE ORIGINAL
 *   - adds EGL_EXT_device_{base,enumeration,query}, EGL_EXT_platform_device,
 *     EGL_KHR_platform_gbm and EGL_MESA_platform_gbm to the client extensions;
 *   - eglQueryDevicesEXT reports one device;
 *   - eglGetPlatformDisplay(EXT) for any platform hands back the default display;
 *   - stubs eglDebugMessageControlKHR, which is looked up unconditionally.
 *
 *   The original always answered EGL_DRM_RENDER_NODE_FILE_EXT with
 *   "/dev/dri/renderD128", whether or not that node existed. That made
 *   `ls /dev/dri` and the shim's own answer disagree, and it is why a
 *   *fabricated* node ended up in a results table. Here the answer comes from
 *   the filesystem: TARKIN_DRM_RENDER if set, else the first renderD* that
 *   exists, else NULL. A caller that can cope without a render node (wlroots
 *   can, and does: it allocates through GBM) will carry on; one that cannot
 *   gets the truth and fails for the right reason.
 *
 *   TARKIN_DRM_PRIMARY does the same for EGL_DRM_DEVICE_FILE_EXT, defaulting to
 *   /dev/dri/card0 only when that path exists.
 *
 * THE ENVIRONMENT IS CLEARED IN THE CHILD DIRECTION
 *   In the constructor, if this process is the one named by TARKIN_EGL_SHIM_EXE,
 *   LD_PRELOAD and LD_LIBRARY_PATH are unset, so every program the compositor
 *   starts uses the system Mesa. That is deliberate: the vendor stack is for the
 *   compositor, not for everything. Without it a child inherits a libEGL it was
 *   never built against.
 *
 * Build:
 *   cc -O2 -shared -fPIC -o tarkin-egl-shim.so tarkin-egl-shim.c -ldl
 * Use:
 *   LD_LIBRARY_PATH=<vendor libdir> LD_PRELOAD=<shim> TARKIN_EGL_SHIM_EXE=labwc \
 *     TARKIN_DRM_PRIMARY=/dev/dri/card0 labwc
 */
#define _GNU_SOURCE
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <glob.h>

#ifndef EGL_DRM_RENDER_NODE_FILE_EXT
#define EGL_DRM_RENDER_NODE_FILE_EXT 0x3377
#endif
#ifndef EGL_DRM_DEVICE_FILE_EXT
#define EGL_DRM_DEVICE_FILE_EXT 0x3233
#endif

static const char *EXTRA_CLIENT = " EGL_EXT_device_base EGL_EXT_device_enumeration EGL_EXT_device_query"
                                  " EGL_EXT_platform_device EGL_KHR_platform_gbm EGL_MESA_platform_gbm";
static EGLDeviceEXT FAKE_DEVICE = (EGLDeviceEXT)(void *)0x51a1c0de;
static char client_ext[4096];
static char render_path[256];
static char primary_path[256];
static int render_known, primary_known;
static int trace;

#define REAL(name) static __typeof__(name) *real_##name; if (!real_##name) real_##name = (__typeof__(name) *)dlsym(RTLD_NEXT, #name)
#define LOG(...) do { if (trace) fprintf(stderr, "[tarkin-egl-shim] " __VA_ARGS__); } while (0)

/* Resolve a DRM node once. Returns 1 and fills `out` when the path exists. */
static int find_node(const char *env, const char *pattern, const char *fallback, char *out, size_t len)
{
	const char *want = getenv(env);
	if (want && *want) {
		if (access(want, F_OK) == 0) { snprintf(out, len, "%s", want); return 1; }
		LOG("%s=%s does not exist; ignoring it\n", env, want);
	}
	{
		glob_t g;
		int found = 0;
		if (glob(pattern, 0, NULL, &g) == 0) {
			for (size_t i = 0; i < g.gl_pathc; i++) {
				if (access(g.gl_pathv[i], F_OK) == 0) {
					snprintf(out, len, "%s", g.gl_pathv[i]);
					found = 1;
					break;
				}
			}
			globfree(&g);
		}
		if (found) return 1;
	}
	/* No render node at all is normal on this platform (KBase has no DRM
	 * render node). Report the primary only if it is really there. */
	if (fallback && access(fallback, F_OK) == 0) {
		snprintf(out, len, "%s", fallback);
		return 1;
	}
	return 0;
}

__attribute__((constructor)) static void shim_init(void)
{
	trace = getenv("TARKIN_EGL_SHIM_TRACE") != NULL;
	render_known = find_node("TARKIN_DRM_RENDER", "/dev/dri/renderD*", NULL,
	                         render_path, sizeof render_path);
	primary_known = find_node("TARKIN_DRM_PRIMARY", "/dev/dri/card*", "/dev/dri/card0",
	                          primary_path, sizeof primary_path);

	{
		char exe[512] = {0};
		ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
		const char *base = n > 0 ? strrchr(exe, '/') : NULL;
		base = base ? base + 1 : exe;
		const char *want = getenv("TARKIN_EGL_SHIM_EXE");
		if (want && *want && !strcmp(base, want)) {
			unsetenv("LD_PRELOAD");
			unsetenv("LD_LIBRARY_PATH");
			LOG("active in %s (pid %d); cleared LD_PRELOAD/LD_LIBRARY_PATH for children\n",
			    base, getpid());
		}
	}
}

static EGLDisplay default_display(void)
{
	static __typeof__(eglGetDisplay) *real_get;
	if (!real_get) real_get = (__typeof__(eglGetDisplay) *)dlsym(RTLD_NEXT, "eglGetDisplay");
	return real_get ? real_get(EGL_DEFAULT_DISPLAY) : EGL_NO_DISPLAY;
}

const char *eglQueryString(EGLDisplay dpy, EGLint name)
{
	REAL(eglQueryString);
	const char *s = real_eglQueryString(dpy, name);
	if (dpy == EGL_NO_DISPLAY && name == EGL_EXTENSIONS) {
		if (!client_ext[0]) snprintf(client_ext, sizeof client_ext, "%s%s", s ? s : "", EXTRA_CLIENT);
		return client_ext;
	}
	return s;
}

EGLDisplay eglGetPlatformDisplay(EGLenum platform, void *native, const EGLAttrib *attrs)
{
	(void)native; (void)attrs;
	LOG("eglGetPlatformDisplay(0x%x) -> default display\n", platform);
	return default_display();
}

EGLDisplay eglGetPlatformDisplayEXT(EGLenum platform, void *native, const EGLint *attrs)
{
	(void)native; (void)attrs;
	LOG("eglGetPlatformDisplayEXT(0x%x) -> default display\n", platform);
	return default_display();
}

EGLBoolean eglQueryDevicesEXT(EGLint max, EGLDeviceEXT *devices, EGLint *num)
{
	if (!num) return EGL_FALSE;
	if (devices && max > 0) devices[0] = FAKE_DEVICE;
	*num = 1;
	return EGL_TRUE;
}

const char *eglQueryDeviceStringEXT(EGLDeviceEXT dev, EGLint name)
{
	if (dev != FAKE_DEVICE) return NULL;
	switch (name) {
	case EGL_EXTENSIONS:
		/* Only promise a render node if one is actually there. */
		return render_known
		       ? "EGL_EXT_device_drm EGL_EXT_device_drm_render_node"
		       : "EGL_EXT_device_drm";
	case EGL_DRM_DEVICE_FILE_EXT:
		return primary_known ? primary_path : NULL;
	case EGL_DRM_RENDER_NODE_FILE_EXT:
		return render_known ? render_path : NULL;
	default:
		return NULL;
	}
}

EGLBoolean eglQueryDeviceAttribEXT(EGLDeviceEXT dev, EGLint attr, EGLAttrib *value)
{
	(void)dev; (void)attr; (void)value;
	return EGL_FALSE;
}

EGLBoolean eglQueryDisplayAttribEXT(EGLDisplay dpy, EGLint attr, EGLAttrib *value)
{
	(void)dpy;
	if (attr == EGL_DEVICE_EXT && value) { *value = (EGLAttrib)FAKE_DEVICE; return EGL_TRUE; }
	return EGL_FALSE;
}

static EGLint stub_eglDebugMessageControlKHR(void *cb, const EGLAttrib *attrs)
{
	(void)cb; (void)attrs;
	return EGL_SUCCESS;
}

__eglMustCastToProperFunctionPointerType eglGetProcAddress(const char *name)
{
	REAL(eglGetProcAddress);
	static const struct { const char *n; void *f; } ours[] = {
		{"eglGetPlatformDisplay", (void *)eglGetPlatformDisplay},
		{"eglGetPlatformDisplayEXT", (void *)eglGetPlatformDisplayEXT},
		{"eglQueryDevicesEXT", (void *)eglQueryDevicesEXT},
		{"eglQueryDeviceStringEXT", (void *)eglQueryDeviceStringEXT},
		{"eglQueryDeviceAttribEXT", (void *)eglQueryDeviceAttribEXT},
		{"eglQueryDisplayAttribEXT", (void *)eglQueryDisplayAttribEXT},
		{"eglQueryString", (void *)eglQueryString},
	};
	for (size_t i = 0; i < sizeof ours / sizeof ours[0]; i++)
		if (!strcmp(name, ours[i].n)) return (__eglMustCastToProperFunctionPointerType)ours[i].f;
	__eglMustCastToProperFunctionPointerType p = real_eglGetProcAddress(name);
	if (!p && !strcmp(name, "eglDebugMessageControlKHR"))
		p = (__eglMustCastToProperFunctionPointerType)stub_eglDebugMessageControlKHR;
	if (!p) LOG("eglGetProcAddress(%s) = NULL\n", name);
	return p;
}
