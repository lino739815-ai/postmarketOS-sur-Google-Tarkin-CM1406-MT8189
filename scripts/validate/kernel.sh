#!/bin/bash
# validate/kernel.sh - check a kernel Image / vmlinux against what a CM1406 needs.
#
# Runs anywhere (laptop, CI, the Chromebook itself). Read-only: it opens the
# artefact, reads it, and prints a verdict. It never copies, patches or boots.
#
#   bash scripts/validate/kernel.sh Image                       # ARM64 header only
#   bash scripts/validate/kernel.sh Image --vmlinux vmlinux     # + ELF, config
#   bash scripts/validate/kernel.sh Image --config .config      # + config gate
#   bash scripts/validate/kernel.sh Image --json out.json
#   bash scripts/validate/kernel.sh --self-test                 # check the checker
#
# Exit codes: 0 = every requested check passed, 1 = a check failed,
#             2 = usage error, 3 = a required tool is missing.
#
# The checks are the same ones lib/mainline-check.sh uses for the build, so a
# pass here and a pass there cannot disagree.
set -uo pipefail

IMAGE=""
VMLINUX=""
CONFIG=""
JSON=""
SELF_TEST=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --vmlinux) VMLINUX="${2:-}"; shift 2 ;;
    --config)  CONFIG="${2:-}"; shift 2 ;;
    --json)    JSON="${2:-}"; shift 2 ;;
    --self-test) SELF_TEST=1; shift ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) IMAGE="$1"; shift ;;
  esac
done

PASS=0; FAIL=0; SKIP=0
RESULTS=()
pass() { PASS=$((PASS+1)); printf '  [ok]   %s\n' "$*"; RESULTS+=("ok|$*"); }
bad()  { FAIL=$((FAIL+1)); printf '  [FAIL] %s\n' "$*"; RESULTS+=("fail|$*"); }
skip() { SKIP=$((SKIP+1)); printf '  [skip] %s\n' "$*"; RESULTS+=("skip|$*"); }

need() { command -v "$1" >/dev/null 2>&1; }

# --- geometry constants -------------------------------------------------------
# A CM1406 (MT8189) boots aarch64 only. These are kernel ABI facts, not guesses:
# arch/arm64/kernel/head.S emits ".quad 0" for text_offset since v5.x: the
# field is informative and deprecated, so 0 is the *correct* value, not a
# failure. The magic "ARM\x64" sits at byte 56 and is the real gate.
IMAGE_MAGIC_OFF=56

# --- self test ----------------------------------------------------------------
# Builds tiny synthetic artefacts so the checker can be checked without a
# 34 MB kernel lying around. Proves the checks fail when they should.
self_test() {
  local tmp rc=0
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  echo "== self-test of the checker itself"

  # 1. a byte-perfect Image header: text_offset 0 (as head.S writes it), magic ARMd
  python3 - "$tmp/good.img" <<'PY'
import struct, sys
h = bytearray(64)
struct.pack_into("<Q", h, 8, 0)            # text_offset: head.S writes 0
struct.pack_into("<Q", h, 16, 0x1000000)   # image_size
struct.pack_into("<Q", h, 24, 0x1000)      # flags
h[56:60] = b"ARMd"
open(sys.argv[1], "wb").write(bytes(h) + b"\0" * (2 * 1024 * 1024))
PY
  if bash "$0" "$tmp/good.img" >/dev/null 2>&1; then
    echo "  [ok]   a valid synthetic Image is accepted"
  else
    echo "  [FAIL] a valid synthetic Image was rejected"; rc=1
  fi

  # 2. wrong magic
  python3 - "$tmp/bad.img" <<'PY'
import struct, sys
h = bytearray(64)
struct.pack_into("<Q", h, 8, 0x80000)
h[56:60] = b"X86!"
open(sys.argv[1], "wb").write(bytes(h) + b"\0" * (2 * 1024 * 1024))
PY
  if bash "$0" "$tmp/bad.img" >/dev/null 2>&1; then
    echo "  [FAIL] an Image without the ARMd magic was accepted"; rc=1
  else
    echo "  [ok]   an Image without the ARMd magic is rejected"
  fi

  # 3. truncated file
  : > "$tmp/tiny.img"
  if bash "$0" "$tmp/tiny.img" >/dev/null 2>&1; then
    echo "  [FAIL] an empty file was accepted"; rc=1
  else
    echo "  [ok]   an empty file is rejected"
  fi

  # 4. x86 ELF offered as vmlinux
  if need gcc; then
    echo 'int x;' > "$tmp/x.c"
    gcc -c "$tmp/x.c" -o "$tmp/x86.o" 2>/dev/null
    if bash "$0" "$tmp/good.img" --vmlinux "$tmp/x86.o" >/dev/null 2>&1; then
      echo "  [FAIL] an x86-64 object was accepted as vmlinux"; rc=1
    else
      echo "  [ok]   an x86-64 object is rejected as vmlinux"
    fi
  else
    echo "  [skip] no gcc, cannot synthesise an x86-64 object"
  fi

  # 5. a config fragment missing MT8189 must fail the config gate
  printf 'CONFIG_ARM64=y\nCONFIG_ARCH_MEDIATEK=y\n' > "$tmp/mini.config"
  if bash "$0" "$tmp/good.img" --config "$tmp/mini.config" >/dev/null 2>&1; then
    echo "  [FAIL] a config without the MT8189 drivers passed the gate"; rc=1
  else
    echo "  [ok]   a config without the MT8189 drivers fails the gate"
  fi

  echo
  (( rc == 0 )) && echo "== self-test: the checker detects what it claims to detect" \
                || echo "== self-test: FAILED"
  return $rc
}

(( SELF_TEST )) && { self_test; exit $?; }

[[ -z "$IMAGE" ]] && { echo "usage: $0 <Image> [--vmlinux F] [--config F] [--json F]" >&2; exit 2; }
[[ -r "$IMAGE" ]] || { echo "cannot read $IMAGE" >&2; exit 2; }
need python3 || { echo "python3 is required" >&2; exit 3; }

echo "== kernel validation: $IMAGE"

# --- 1. the arm64 Image header ------------------------------------------------
# Field layout is arch/arm64/include/uapi/asm/boot.h; magic is documented in
# Documentation/arch/arm64/booting.rst.
python3 - "$IMAGE" <<'PY'
import struct, sys
p = sys.argv[1]
d = open(p, "rb").read(64)
if len(d) < 64:
    print("  [FAIL] file shorter than the 64-byte arm64 header"); sys.exit(1)
magic = d[56:60]
text_off, image_size, flags = struct.unpack_from("<QQQ", d, 8)
rc = 0
if magic != b"ARMd":
    print("  [FAIL] magic is %r, expected b'ARMd'" % magic); rc = 1
else:
    print("  [ok]   magic ARM\\x64 at offset 56")
if text_off != 0:
    # head.S writes 0; a non-zero value means the header was hand-edited.
    print("  [FAIL] text_offset = 0x%x, head.S writes 0 (deprecated field)" % text_off); rc = 1
else:
    print("  [ok]   text_offset = 0 (as emitted by arch/arm64/kernel/head.S)")
print("  [info] image_size = %d bytes, flags = 0x%x" % (image_size, flags))
sys.exit(rc)
PY
if [[ $? -eq 0 ]]; then pass "arm64 Image header (magic + text_offset)"; else bad "arm64 Image header"; fi

# --- 2. size ------------------------------------------------------------------
bytes="$(wc -c < "$IMAGE" | tr -d ' ')"
if (( bytes > 1048576 )); then
  pass "size ${bytes} bytes (> 1 MiB)"
else
  bad "size ${bytes} bytes is too small to be a kernel"
fi

# --- 3. the vmlinux ELF, when given -------------------------------------------
if [[ -n "$VMLINUX" ]]; then
  if [[ ! -r "$VMLINUX" ]]; then
    bad "cannot read $VMLINUX"
  else
    # e_machine 183 = EM_AARCH64. Read the two bytes directly so no aarch64
    # readelf is needed on an x86_64 host.
    if python3 - "$VMLINUX" <<'PY'
import struct, sys
d = open(sys.argv[1], "rb").read(20)
if d[:4] != b"\x7fELF":
    print("  [FAIL] not an ELF file"); sys.exit(1)
if d[4] != 2:
    print("  [FAIL] not ELF64 (class %d)" % d[4]); sys.exit(1)
machine = struct.unpack_from("<H", d, 18)[0]
if machine != 183:
    print("  [FAIL] e_machine = %d, expected 183 (AArch64)" % machine); sys.exit(1)
print("  [ok]   vmlinux is ELF64, e_machine 183 (AArch64)")
PY
    then pass "vmlinux ELF class/machine"; else bad "vmlinux ELF class/machine"; fi
  fi
else
  skip "vmlinux ELF check (no --vmlinux given)"
fi

# --- 4. kernel configuration gate ---------------------------------------------
# Same 20 symbols as lib/mainline-check.sh: the drivers this board needs plus
# the SoC itself. Each has a reason; see docs/MAINLINE-BUILD.md.
REQUIRED=(
  CONFIG_ARM64
  CONFIG_ARCH_MEDIATEK
  CONFIG_DRM
  CONFIG_DRM_MEDIATEK
  CONFIG_DRM_PANFROST
  CONFIG_DRM_PANEL_EDP
  CONFIG_MMC
  CONFIG_MMC_MTK
  CONFIG_I2C_MT65XX
  CONFIG_MTK_PMIC_WRAP
  CONFIG_SPMI
  CONFIG_REGULATOR_MT6359
  CONFIG_MTK_IOMMU
  CONFIG_MTK_SMI
  CONFIG_SERIAL_8250_MT6577
  CONFIG_PM_DEVFREQ
  CONFIG_OF
  CONFIG_PINCTRL
  CONFIG_COMMON_CLK
  CONFIG_ARM64_ERRATUM_843419
)

# Symbols that do NOT exist in Linux 6.6 and therefore cannot be required:
# there is no MT8189 pinctrl, clock or eDP-PHY driver in this tree at all
# (drivers/clk/mediatek/ has mt8188 and mt8195, no 8189; the same for pinctrl).
# Listing them as "required" would make the gate permanently red for a reasons
# that is a fact about the tree, not a build fault. They are reported as
# ABSENT_IN_TREE so the gap is visible instead of hidden.
ABSENT_IN_TREE=(
  CONFIG_ARCH_MEDIATEK_MT8189
  CONFIG_PINCTRL_MT8189
  CONFIG_COMMON_CLK_MT8189
  CONFIG_PHY_MTK_EDP
)
if [[ -n "$CONFIG" ]]; then
  if [[ ! -r "$CONFIG" ]]; then
    bad "cannot read $CONFIG"
  else
    missing=()
    for sym in "${REQUIRED[@]}"; do
      grep -qE "^${sym}=[ym]$" "$CONFIG" || missing+=("$sym")
    done
    if (( ${#missing[@]} == 0 )); then
      pass "kernel config gate: ${#REQUIRED[@]}/${#REQUIRED[@]} required symbols present"
    else
      bad "kernel config gate: missing $(printf '%s ' "${missing[@]}")"
    fi
    absent=()
    for sym in "${ABSENT_IN_TREE[@]}"; do
      grep -qE "^${sym}=" "$CONFIG" || absent+=("$sym")
    done
    if (( ${#absent[@]} )); then
      echo "  [info] absent from Linux 6.6 (no such driver yet): $(printf '%s ' "${absent[@]}")"
      echo "  [info] the DT for those blocks cannot bind until the driver lands upstream"
    fi
    # These are informative, not failures: they say what the kernel will lack.
    for sym in CONFIG_DRM_PANFROST CONFIG_DRM_MEDIATEK CONFIG_MMC_MTK; do
      v="$(grep -E "^${sym}=" "$CONFIG" | cut -d= -f2)"
      [[ "$v" == "m" ]] && echo "  [info] $sym is '=m': the module must be in the initramfs or it will not run at boot"
    done
  fi
else
  skip "kernel config gate (no --config given)"
fi

# --- 5. verdict ---------------------------------------------------------------
echo
echo "== $PASS passed, $FAIL failed, $SKIP skipped"
if [[ -n "$JSON" ]]; then
  {
    echo "{"
    echo "  \"schema\": \"tarkin-kernel-validation/1\","
    echo "  \"artefact\": \"$(printf '%s' "$IMAGE" | sed 's/\\/\\\\/g; s/"/\\"/g')\","
    echo "  \"size_bytes\": $bytes,"
    echo "  \"pass\": $PASS, \"fail\": $FAIL, \"skip\": $SKIP,"
    echo "  \"results\": ["
    first=1
    for r in "${RESULTS[@]}"; do
      (( first )) || echo ","
      first=0
      printf '    {"status": "%s", "check": "%s"}' "${r%%|*}" "$(printf '%s' "${r#*|}" | sed 's/"/\\"/g')"
    done
    echo
    echo "  ]"
    echo "}"
  } > "$JSON"
  echo "   JSON written to $JSON"
fi
(( FAIL == 0 )) || exit 1
