#!/bin/sh
# collect-phase18-report.sh - one bundle the friend can send back.
#
# Runs on the CM1406. Collects the GPU and video runtime tests, the kernel's own
# view of the Mali and decoder devices, and the boot log lines that matter, into
# ONE directory that can be copied to a stick or pasted back as text.
#
#   collect-phase18-report.sh                 -> ./tarkin-phase18-<host>-<date>/
#   collect-phase18-report.sh --out DIR
#   collect-phase18-report.sh --decode FILE   also run the decode test on FILE
#
# Nothing here is destructive. It does not touch firmware, GBB flags, boot
# settings, the ChromeOS partitions or the eMMC. Everything it writes goes into
# the one output directory.
#
# PRIVACY: the report contains the kernel log lines matching gpu/video patterns
# only -- not the whole dmesg -- and no Wi-Fi names, credentials or MAC
# addresses. Read PRIVACY.txt in the output before sending it.
set -u

OUT=""
DECODE=""
while [ $# -gt 0 ]; do
	case "$1" in
	--out) [ $# -ge 2 ] || { echo "--out needs a path" >&2; exit 2; }; OUT="$2"; shift ;;
	--decode) [ $# -ge 2 ] || { echo "--decode needs a file" >&2; exit 2; }; DECODE="$2"; shift ;;
	-h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
	shift
done

HERE="$(cd "$(dirname "$0")" && pwd)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null || echo unknown)"
HOST="$(cat /etc/hostname 2>/dev/null || uname -n 2>/dev/null || echo tarkin)"
[ -n "$OUT" ] || OUT="./tarkin-phase18-${HOST}-${STAMP}"

# Never overwrite an existing bundle: a second run silently replacing the first
# is how two reports become one and a result is lost.
if [ -e "$OUT" ]; then
	OUT="${OUT}.$$"
fi
mkdir -p "$OUT" || { echo "cannot create $OUT" >&2; exit 1; }

say() { printf '%s\n' "$*"; }

say "== collecting into $OUT"

# --- 1. identity -----------------------------------------------------------
{
	echo "schema=tarkin-phase18-report/1"
	echo "collected_utc=$STAMP"
	echo "host=$HOST"
	echo "kernel=$(uname -r 2>/dev/null)"
	echo "arch=$(uname -m 2>/dev/null)"
	echo "cmdline=$(cat /proc/cmdline 2>/dev/null)"
	echo "boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
} >"$OUT/identity.txt" 2>&1

for m in /proc/device-tree/model /sys/firmware/devicetree/base/model; do
	if [ -r "$m" ]; then tr -d '\0' <"$m" >"$OUT/board-model.txt"; break; fi
done

# --- 2. the two runtime tests ----------------------------------------------
GPURC=0
if [ -x "$HERE/test-gpu-runtime.sh" ]; then
	sh "$HERE/test-gpu-runtime.sh" >"$OUT/gpu.txt" 2>&1
	GPURC=$?
	sh "$HERE/test-gpu-runtime.sh" --json --out "$OUT/gpu.json" >/dev/null 2>&1
else
	echo "test-gpu-runtime.sh is not next to this script" >"$OUT/gpu.txt"
	GPURC=127
fi
echo "gpu_test_exit=$GPURC" >>"$OUT/identity.txt"

VIDRC=0
if [ -x "$HERE/test-video-runtime.sh" ]; then
	if [ -n "$DECODE" ]; then
		sh "$HERE/test-video-runtime.sh" --decode "$DECODE" >"$OUT/video.txt" 2>&1
		VIDRC=$?
		sh "$HERE/test-video-runtime.sh" --json --out "$OUT/video.json" --decode "$DECODE" >/dev/null 2>&1
	else
		sh "$HERE/test-video-runtime.sh" >"$OUT/video.txt" 2>&1
		VIDRC=$?
		sh "$HERE/test-video-runtime.sh" --json --out "$OUT/video.json" >/dev/null 2>&1
	fi
else
	echo "test-video-runtime.sh is not next to this script" >"$OUT/video.txt"
	VIDRC=127
fi
echo "video_test_exit=$VIDRC" >>"$OUT/identity.txt"

# --- 3. the GPU report tool, if the rootfs has it --------------------------
if command -v tarkin-gpu-report >/dev/null 2>&1; then
	tarkin-gpu-report --json --out "$OUT/gpu-report.json" >"$OUT/gpu-report.txt" 2>&1
	echo "gpu_report_exit=$?" >>"$OUT/identity.txt"
else
	echo "tarkin-gpu-report is not installed on this system" >"$OUT/gpu-report.txt"
fi
if command -v tarkin-video >/dev/null 2>&1; then
	tarkin-video --json >"$OUT/tarkin-video.json" 2>&1
	echo "tarkin_video_exit=$?" >>"$OUT/identity.txt"
fi

# --- 4. raw kernel view ----------------------------------------------------
{
	echo "## /dev/mali0 and /dev/dri"
	ls -l /dev/mali0 /dev/dri/ 2>&1
	echo
	echo "## /sys/class/drm"
	ls -l /sys/class/drm/ 2>&1
	echo
	echo "## video4linux"
	for d in /sys/class/video4linux/*; do
		[ -e "$d/name" ] || continue
		echo "$(basename "$d"): $(cat "$d/name" 2>/dev/null)"
	done 2>&1
	echo
	echo "## media devices"
	for d in /sys/class/media/*; do
		[ -e "$d" ] && echo "$(basename "$d") -> $(readlink -f "$d" 2>/dev/null)"
	done 2>&1
	echo
	echo "## remoteproc"
	for d in /sys/class/remoteproc/*; do
		[ -e "$d" ] || continue
		echo "$(basename "$d"): $(cat "$d/state" 2>/dev/null)"
	done 2>&1
	echo
	echo "## modules of interest"
	for m in panfrost mali_kbase mtk_scp mtk_vcodec mtk_vcodec_dec; do
		[ -d "/sys/module/$m" ] && echo "$m: present"
	done 2>&1
} >"$OUT/kernel-view.txt" 2>&1

# --- 5. the log lines that matter, not the whole log ----------------------
# Filtered on purpose: a full dmesg carries Wi-Fi SSIDs, MAC addresses and
# paths with the user name in them, and none of that helps anyone debug a GPU.
dmesg 2>/dev/null | grep -iE 'mali|kbase|panfrost|vcodec|vdec|scp|rproc|drm' \
	>"$OUT/dmesg-gpu-video.txt" 2>&1 || true

# --- 6. what is installed --------------------------------------------------
{
	for p in linux-firmware-mediatek mesa mesa-utils libdrm libva libva-utils \
	         ffmpeg gst-plugins-bad gcc musl-dev meson; do
		printf '%s: ' "$p"
		if command -v apk >/dev/null 2>&1; then
			if apk info -e "$p" >/dev/null 2>&1; then echo installed; else echo absent; fi
		else
			echo "no apk on this system"
		fi
	done
} >"$OUT/packages.txt" 2>&1

# --- 7. privacy note and a hash of everything -----------------------------
cat >"$OUT/PRIVACY.txt" <<'TXT'
This bundle contains:
  - the machine's hostname, kernel version and kernel command line;
  - GPU/video facts (device nodes, sysfs, module presence);
  - kernel log lines matching mali|kbase|panfrost|vcodec|vdec|scp|rproc|drm ONLY,
    not the full dmesg;
  - the output of the GPU and video runtime tests;
  - which packages are installed.

It does NOT contain Wi-Fi names or passwords, MAC addresses, user files, or the
full system log. Read this directory before sending it; if anything in it should
not leave the machine, delete that file. The kernel command line can carry a
serial number on some builds -- check it.
TXT

if command -v sha256sum >/dev/null 2>&1; then
	(cd "$OUT" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + 2>/dev/null | sort -k2) \
		>"$OUT/SHA256SUMS"
fi

# --- 8. one JSON summary, so a machine can read the bundle too ------------
{
	printf '{"schema":"tarkin-phase18-bundle/1",'
	printf '"collected_utc":"%s",' "$STAMP"
	printf '"host":"%s",' "$HOST"
	printf '"kernel":"%s",' "$(uname -r 2>/dev/null)"
	printf '"gpu_test_exit":%d,' "$GPURC"
	printf '"video_test_exit":%d,' "$VIDRC"
	printf '"files":['
	first=1
	for f in identity.txt board-model.txt gpu.json gpu.txt video.json video.txt \
	         gpu-report.json kernel-view.txt dmesg-gpu-video.txt packages.txt; do
		[ -e "$OUT/$f" ] || continue
		[ "$first" = 1 ] || printf ','
		first=0
		printf '"%s"' "$f"
	done
	printf ']}\n'
} >"$OUT/summary.json"

say ""
say "== bundle: $OUT"
find "$OUT" -maxdepth 1 -type f -printf '   %-24f %s bytes\n' 2>/dev/null | sort
say ""
say "gpu test exit:   $GPURC"
say "video test exit: $VIDRC"
say ""
say "Send the whole directory, or:"
say "  tar czf /tmp/phase18.tgz -C $(dirname "$OUT") $(basename "$OUT")"
say "  base64 /tmp/phase18.tgz   # if you can only paste text"
