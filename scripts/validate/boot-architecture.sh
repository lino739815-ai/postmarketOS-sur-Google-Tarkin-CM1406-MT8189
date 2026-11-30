#!/bin/bash
# boot-architecture.sh - read-only consistency checks for the phase-7 boot design.
#
# Usage:
#   bash scripts/validate/boot-architecture.sh --fit  <its-or-json>
#   bash scripts/validate/boot-architecture.sh --image <arm64-Image>
#   bash scripts/validate/boot-architecture.sh --tools <none|lzma|lz4>
#   bash scripts/validate/boot-architecture.sh --tree-modules <root> <release>
#   bash scripts/validate/boot-architecture.sh --tree <directory>
#   bash scripts/validate/boot-architecture.sh --docs [<repo-root>]
#   bash scripts/validate/boot-architecture.sh --self-test
#
# It NEVER writes: no block device, no root, no partition, no signature. It
# reads a description, a directory tree or this repository, and either reports
# agreement with the documented contracts or exits non-zero.
#
# The three contracts it enforces:
#   1. depthcharge FIT rules   (src/boot/fit.c of coreboot/depthcharge)
#   2. the kernel-set paths    (v6.6 firmware loader + Alpine kmod/alpine-baselayout)
#   3. document consistency    (docs never turn a plan into a hardware claim)
#
# Exit codes: 0 all checks passed, 1 a check failed, 2 usage, 3 input missing.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"

FAILED=0
CHECKS=0

ok()   { printf '  [ok]   %s\n' "$*"; CHECKS=$((CHECKS + 1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; CHECKS=$((CHECKS + 1)); FAILED=$((FAILED + 1)); }
info() { printf '  [info] %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. depthcharge FIT contract
#
# From src/boot/fit.c (coreboot/depthcharge):
#   - "ERROR: config %s has no kernel, skipping."
#   - "ERROR: config %s has no FDT, skipping."
#   - compression is one of none|lzma|lz4, anything else is CompressionInvalid
#   - "Ramdisk compression not supported."
# The same rules, applied to a *description* of a FIT, before anything is built.
# Accepted input: JSON with {"images":{"<name>":{"data":..,"compression":..}},
# "configurations":{"<name>":{"kernel":..,"fdt":..,"ramdisk":..,"compatible":..}}}
# ---------------------------------------------------------------------------
# Accepted input: a device-tree-source fragment (.its, or any dts-like text with
# an "images" node and a "configurations" node). Structure is flattened first so
# the parser is line-oriented and does not depend on jq/python.
fit_check() {
  local file="$1"
  [[ -f "$file" ]] || { echo "not a file: $file" >&2; return 3; }

  local norm
  # Block comments first. An .its written for humans carries `/* ... */` notes
  # that mention "{", "}" and "=" freely, and the flattening below would take
  # them for structure: a single comment turned the whole parse inside out.
  # Block comments first, and with a small awk state machine rather than a
  # regex: an .its written for humans carries /* ... */ notes that mention "{",
  # "}", "=" and hand-made quote characters freely, and the flattening below
  # would take them for structure. One comment was enough to turn the whole
  # parse inside out. Comment bytes become spaces, so line numbers survive.
  norm="$(awk '
    BEGIN { inc = 0 }
    {
      out = ""; rest = $0
      while (length(rest) > 0) {
        if (inc) {
          i = index(rest, "*/")
          if (i == 0) { rest = "" }
          else { rest = substr(rest, i + 2); inc = 0 }
        } else {
          i = index(rest, "/*")
          if (i == 0) { out = out rest; rest = "" }
          else { out = out substr(rest, 1, i - 1); rest = substr(rest, i + 2); inc = 1 }
        }
      }
      print out
    }' "$file" | tr '\n' ' ' | sed 's/[{};]/&\n/g')"

  local report rc
  report="$(awk '
    BEGIN { depth = 0; stack[0] = "" }
    # An opening brace starts a node only if the line looks like a node name: a
    # bare word (dashes and digits allowed), optionally prefixed "label:". The
    # first version took any line without "=" that ends in "{", and
    # `data = /incbin/("kernel.bin")` -- which contains a "=" -- was fine, but a
    # value containing "{" was not, and any line with a "{" in a comment could
    # reset the path to the root. Getting this wrong makes every node path
    # "/", and then every "does this reference resolve" answer is "no".
    /^[[:space:]]*([A-Za-z0-9_.-]+:)?[[:space:]]*[A-Za-z0-9_.@-]+[[:space:]]*\{[[:space:]]*$/ {
      name = $0
      sub(/^[[:space:]]*/, "", name)
      sub(/[[:space:]]*\{[[:space:]]*$/, "", name)
      sub(/^.*:/, "", name)
      gsub(/[[:space:],]/, "", name)
      depth++
      stack[depth] = name
      next
    }
    # "/ {" is the root; it must not be mistaken for a node called "/".
    /^[[:space:]]*\/[[:space:]]*\{[[:space:]]*$/ { depth = 0; stack[0] = ""; next }
    /^[[:space:]]*\}/ { if (depth > 0) depth--; next }
    /=/ {
      eq = index($0, "=")
      k = substr($0, 1, eq - 1); v = substr($0, eq + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      gsub(/;$/, "", v)
      if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
      path = ""
      for (i = 1; i <= depth; i++) path = path "/" stack[i]
      prop[path, k] = v
      nodes[path] = 1
      next
    }
    END {
      seen_cfg = 0
      for (p in nodes) {
        if (p ~ /\/configurations\/[^\/]+$/) {
          seen_cfg = 1
          cname = p; sub(/.*\//, "", cname)
          if ((p, "kernel") in prop) printf "OKC %s kernel = %s\n", cname, prop[p, "kernel"]
          else printf "FAIL config %s has no kernel (depthcharge: \"config has no kernel, skipping\")\n", cname
          if ((p, "fdt") in prop) printf "OKC %s fdt = %s\n", cname, prop[p, "fdt"]
          else printf "FAIL config %s has no fdt (depthcharge: \"config has no FDT, skipping\")\n", cname
          if ((p, "ramdisk") in prop) printf "INFO config %s declares a ramdisk (must be stored uncompressed)\n", cname
        }
        if (p ~ /\/images\/[^\/]+$/) {
          iname = p; sub(/.*\//, "", iname)
          if ((p, "compression") in prop) printf "COMP %s %s\n", iname, prop[p, "compression"]
          if ((p, "type") in prop)        printf "TYPE %s %s\n", iname, prop[p, "type"]
          if ((p, "data") in prop)        printf "DATALEN %s %d\n", iname, length(prop[p, "data"])
        }
      }
      if (!seen_cfg) printf "FAIL no configurations node: depthcharge ranks configs by compatible\n"
      # Every name a configuration lists must actually be a node under /images.
      # depthcharge resolves these by name and skips a configuration it cannot
      # resolve -- so an FIT full of correctly typed images but referring to
      # nodes that do not exist is a valid FIT that the firmware ignores. That
      # is a silent failure, which is why it is checked here.
      for (p in nodes) {
        if (p !~ /\/configurations\/[^\/]+$/) continue
        cname = p; sub(/.*\//, "", cname)
        if (!((p, "fdt") in prop)) continue
        n = split(prop[p, "fdt"], refs, /[",]+/)
        for (i = 1; i <= n; i++) {
          gsub(/^[ \t]+|[ \t]+$/, "", refs[i])
          if (refs[i] == "") continue
          rp = "/images/" refs[i]
          if (rp in nodes) printf "REFOK fdt %s %s\n", cname, refs[i]
          else             printf "REFBAD fdt %s %s\n", cname, refs[i]
        }
      }
      for (p in nodes) {
        if (p !~ /\/configurations\/[^\/]+$/) continue
        cname = p; sub(/.*\//, "", cname)
        if (!((p, "kernel") in prop)) continue
        kref = prop[p, "kernel"]
        gsub(/[",]/, "", kref); gsub(/^[ \t]+|[ \t]+$/, "", kref)
        if (kref == "") continue
        if (("/images/" kref) in nodes) printf "REFOK kernel %s %s\n", cname, kref
        else                            printf "REFBAD kernel %s %s\n", cname, kref
      }
    }
  ' <<<"$norm")"

  if [[ -z "$report" ]]; then
    bad "could not parse any image or configuration out of $file"
    return 1
  fi

  local kind a b
  while read -r kind a b; do
    [[ -n "${kind:-}" ]] || continue
    case "$kind" in
      OKC)  ok "config '$a' names $b" ;;
      REFOK)
        # "REFOK <kernel|fdt> <config> <node>"
        local rf=${b%% *}; local rest=${b#* }; local rc_=${rest%% *}; local rn=${rest#* }
        ok "config '$rc_' $rf -> images/$rn resolves" ;;
      REFBAD)
        local rf=${b%% *}; local rest=${b#* }; local rc_=${rest%% *}; local rn=${rest#* }
        bad "config '$rc_' $rf -> images/$rn does NOT exist: depthcharge would skip this configuration" ;;
      FAIL) bad "$a $b" ;;
      INFO) info "$a $b" ;;
      COMP)
        case "$b" in
          none|lzma|lz4) ok "image '$a' compression '$b' is supported by depthcharge" ;;
          *) bad "image '$a' compression '$b' is NOT supported by depthcharge (only none, lzma, lz4; gzip in particular is invalid)" ;;
        esac
        ;;
      TYPE)
        case "$b" in
          kernel|flat_dt|flat_dt_1|ramdisk) ok "image '$a' declares type '$b'" ;;
          *) info "image '$a' declares type '$b' (depthcharge reads flat_dt only for the fdt)" ;;
        esac
        ;;
      DATALEN)
        # An empty data property is a FIT that names an image it does not carry:
        # depthcharge would relocate zero bytes and jump into nothing.
        if (( b > 0 )); then ok "image '$a' carries $b byte(s) of data"; else bad "image '$a' has an EMPTY data property"; fi
        ;;
    esac
  done <<<"$report"

  return $(( FAILED > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# 2. kernel-set path contract
#
# Linux 6.6, drivers/base/firmware_loader/main.c, fw_path[]:
#     /lib/firmware/updates/<release>, /lib/firmware/updates,
#     /lib/firmware/<release>,         /lib/firmware
# kmod 34.4 meson.build: MODULE_DIRECTORY defaults to /lib/modules.
# alpine-baselayout 3.8.0 creates /lib as a real directory (not usr-merged).
# So: on a booted stick, <root>/lib/modules/<ver> and
# <root>/lib/firmware/updates must exist, /lib must not be a dangling link,
# and a usr-merged tree must still expose both paths.
# ---------------------------------------------------------------------------
tree_check() {
  local dir="$1"
  [[ -d "$dir" ]] || { echo "not a directory: $dir" >&2; return 3; }
  dir="${dir%/}"

  # Is /lib present at all?
  if [[ -L "$dir/lib" ]]; then
    local target
    target="$(readlink "$dir/lib")"
    if [[ -d "$dir/lib" ]]; then
      info "/lib is a symlink -> $target (usr-merged tree)"
    else
      bad "/lib is a dangling symlink -> $target: neither the firmware loader nor modprobe will find anything"
      return 1
    fi
  elif [[ -d "$dir/lib" ]]; then
    info "/lib is a real directory (Alpine's default: not usr-merged)"
  else
    bad "/lib does not exist: the firmware loader and modprobe search /lib only"
  fi

  # Modules.
  local mods=()
  local d
  for d in "$dir"/lib/modules/*; do
    [[ -d "$d" ]] && mods+=("$(basename "$d")")
  done
  if (( ${#mods[@]} == 0 )); then
    bad "no module tree under $dir/lib/modules (modprobe would find nothing)"
  else
    ok "module tree(s) under /lib/modules: ${mods[*]}"
  fi

  # A version recorded by the installer must have a matching tree.
  if [[ -f "$dir/etc/tarkin/kernel-release" ]]; then
    local rel
    rel="$(tr -d '\n' < "$dir/etc/tarkin/kernel-release")"
    if [[ -d "$dir/lib/modules/$rel" ]]; then
      ok "/etc/tarkin/kernel-release ($rel) matches /lib/modules/$rel"
    else
      bad "/etc/tarkin/kernel-release says '$rel' but /lib/modules/$rel does not exist"
    fi
  else
    info "no /etc/tarkin/kernel-release: the tree was not produced by the installer"
  fi

  # Firmware, at the loader's own path.
  if [[ -d "$dir/lib/firmware/updates" ]]; then
    local n
    n="$(find "$dir/lib/firmware/updates" -type f 2>/dev/null | wc -l)"
    ok "/lib/firmware/updates exists ($n file(s)): on the kernel's search path"
  elif [[ -d "$dir/lib/firmware" ]]; then
    info "/lib/firmware exists but /lib/firmware/updates does not; the kernel also reads /lib/firmware"
  else
    bad "no /lib/firmware at all: the kernel would not find any firmware"
  fi

  # The defect this phase found: payload parked where no loader looks.
  if [[ -d "$dir/usr/lib/modules" && ! -d "$dir/lib/modules" ]]; then
    bad "modules are under /usr/lib/modules while /lib/modules is absent: this is exactly the phase-7 defect"
  fi

  return $(( FAILED > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# 2b. kernel image contract
#
# The payload inside a FIT config is an arm64 Image, not a vmlinux: depthcharge
# relocates it and jumps to the entry point. The header (arch/arm64/include/
# asm/image.h) is enough to prove a file is one, without unpacking it:
#   offset 0x38: magic "ARM\x64" (little endian 0x644d5241)
#   offset 0x08: text_offset   (must be 0 for the arm64 Image format)
#   offset 0x10: image_size
#   offset 0x18: flags         (bit 3 = PE header present; bits 0-2 = endianness;
#                               0x0a means "little endian, page size 4K")
# A file that is not an Image cannot be put in a FIT config, whatever else is
# right about it.
# ---------------------------------------------------------------------------
image_check() {
  local f="$1"
  [[ -f "$f" ]] || { echo "not a file: $f" >&2; return 3; }
  local size
  size="$(stat -c %s "$f")"
  if (( size < 64 )); then
    bad "file is $size byte(s): too small to hold an arm64 Image header"
    return 1
  fi

  local magic
  magic="$(dd if="$f" bs=1 skip=56 count=4 status=none 2>/dev/null | od -An -tx1 | tr -s ' ' | sed 's/^ //')"
  if [[ "$magic" == "41 52 4d 64" ]]; then
    ok "arm64 Image magic ARM\\x64 at offset 56"
  else
    bad "no arm64 Image magic at offset 56 (found '$magic'): this is not a bootable arm64 Image"
    return 1
  fi

  local text_off
  text_off="$(dd if="$f" bs=1 skip=8 count=8 status=none 2>/dev/null | od -An -tu8 | tr -d ' ')"
  if [[ "$text_off" == "0" ]]; then
    ok "text_offset = 0 (arm64 Image format)"
  else
    bad "text_offset = $text_off, expected 0 for the arm64 Image format"
  fi

  local img_size flags
  img_size="$(dd if="$f" bs=1 skip=16 count=8 status=none 2>/dev/null | od -An -tu8 | tr -d ' ')"
  flags="$(dd if="$f" bs=1 skip=24 count=8 status=none 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  if [[ -n "$img_size" ]] && (( img_size <= size )); then
    ok "image_size = $img_size <= file size $size"
  else
    bad "image_size ($img_size) exceeds the file size ($size)"
  fi
  if [[ "$flags" == "0a00000000000000" ]]; then
    ok "header flags 0x0a (little endian, 4K pages)"
  else
    info "header flags 0x$flags (expected 0x0a for little endian / 4K pages)"
  fi
  return $(( FAILED > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# 2c. what the boot needs besides the files
#
# depthcharge decodes exactly two compressed formats. If a FIT we are about to
# build uses one of them, the tool that produces it must exist, or the build
# fails halfway and looks like a kernel problem.
# ---------------------------------------------------------------------------
tools_check() {
  local need="$1"
  case "$need" in
    lzma)
      if command -v xz >/dev/null 2>&1; then ok "lzma payloads: xz is available"
      else bad "lzma payloads requested but xz is missing: the FIT cannot be built"; fi ;;
    lz4)
      if command -v lz4 >/dev/null 2>&1; then ok "lz4 payloads: lz4 is available"
      else bad "lz4 payloads requested but lz4 is missing: the FIT cannot be built"; fi ;;
    none)
      ok "uncompressed payloads need no extra tool" ;;
    *)
      bad "unknown compression '$need'" ;;
  esac
  return $(( FAILED > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# 2d. module identity inside a tree (delegates to scripts/lib-modules.sh)
#
# The layout check above answers "are the files where the loaders look?".
# This answers "is it the right build?" — vermagic, architecture, depmod
# indexes, dependency closure and the firmware each module declares.
# ---------------------------------------------------------------------------
tree_modules_check() {
  local root="${1:-}" rel="${2:-}"
  if [[ -z "$root" || -z "$rel" ]]; then
    echo "usage: --tree-modules <root> <release>" >&2
    return 2
  fi
  [[ -d "$root" ]] || { echo "not a directory: $root" >&2; return 3; }
  # shellcheck source=../lib-modules.sh
  . "$HERE/../lib-modules.sh"
  local line rc=0
  while IFS= read -r line; do
    case "$line" in
      ok\ *)   ok "${line#ok   }" ;;
      info\ *) info "${line#info }" ;;
      fail\ *) bad "${line#fail }" ;;
      *)        info "$line" ;;
    esac
  done < <(tarkin_verify_kernel_set "$root" "$rel" 2>&1) || true
  # the helper's own exit status is what matters, not the loop's
  tarkin_verify_kernel_set "$root" "$rel" >/dev/null 2>&1 || rc=1
  return $rc
}

# ---------------------------------------------------------------------------
# 3. document consistency
#
# Phase-7 documents describe a plan and must keep saying so. Each must exist and
# must contain its "nothing was tested on hardware" statement; the architecture
# document must still name Architecture A as the chosen one.
# ---------------------------------------------------------------------------
docs_check() {
  local root="${1:-$ROOT}"
  local d
  local docs=(
    "docs/PHASE7-BOOT-ARCHITECTURE.md"
    "docs/PHASE7-KERNEL-COMPATIBILITY.md"
    "docs/PHASE7-USB-LAYOUT.md"
    "docs/PHASE7-IMPLEMENTATION-PLAN.md"
  )
  for d in "${docs[@]}"; do
    if [[ ! -f "$root/$d" ]]; then
      bad "missing $d"
      continue
    fi
    if grep -qi 'no byte was written to a chromebook' "$root/$d"; then
      ok "$(basename "$d") keeps its 'no hardware writes' statement"
    else
      bad "$(basename "$d") lost its 'no byte was written to a Chromebook' statement"
    fi
  done

  local arch="$root/docs/PHASE7-BOOT-ARCHITECTURE.md"
  if [[ -f "$arch" ]]; then
    if grep -q 'Architecture A is implemented first' "$arch"; then
      ok "the architecture document still states the decision"
    else
      bad "the architecture document no longer states that Architecture A is implemented first"
    fi
    if grep -qiE 'does not claim Architecture B boots|does not boot today' "$arch"; then
      ok "the architecture document still refuses to claim Architecture B boots"
    else
      bad "the architecture document no longer refuses a boot claim for Architecture B"
    fi
  fi

  # No phase-7 document may claim a hardware result.
  for d in "${docs[@]}"; do
    [[ -f "$root/$d" ]] || continue
    if grep -qiE 'we (have )?tested on (the )?(chromebook|cm1406)|booted on the (cm1406|chromebook)' "$root/$d"; then
      bad "$(basename "$d") claims a hardware test"
    fi
  done

  return $(( FAILED > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# self-test: the checker must reject what it says it rejects.
# ---------------------------------------------------------------------------
self_test() {
  local tmp rc
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT

  # (a) a good FIT description passes
  cat > "$tmp/good.its" <<'ITS'
/dts-v1/;
/ {
    images {
        kernel {
            data = "kernel-bytes";
            compression = "none";
        };
        fdt-tarkin {
            data = "fdt-bytes";
            compression = "none";
        };
    };
    configurations {
        conf-tarkin {
            kernel = "kernel";
            fdt = "fdt-tarkin";
            compatible = "google,tarkin";
        };
    };
};
ITS
  FAILED=0; CHECKS=0
  fit_check "$tmp/good.its" >/dev/null 2>&1
  rc=$?
  if (( rc == 0 )); then ok "self-test: a valid FIT config is accepted"; else bad "self-test: a valid FIT config was rejected"; fi

  # (b) gzip is refused
  sed 's/"none"/"gzip"/' "$tmp/good.its" > "$tmp/gz.its"
  FAILED=0; CHECKS=0
  fit_check "$tmp/gz.its" >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then ok "self-test: gzip compression is refused"; else bad "self-test: gzip compression was accepted"; fi

  # (c) a config without an fdt is refused
  sed '/fdt = "fdt-tarkin";/d' "$tmp/good.its" > "$tmp/nofdt.its"
  FAILED=0; CHECKS=0
  fit_check "$tmp/nofdt.its" >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then ok "self-test: a config with no fdt is refused"; else bad "self-test: a config with no fdt was accepted"; fi

  # (d) an Alpine-shaped tree with the payload in the right place passes
  mkdir -p "$tmp/t1/lib/modules/6.6.147" "$tmp/t1/lib/firmware/updates/mediatek" \
           "$tmp/t1/usr/lib" "$tmp/t1/etc/tarkin"
  printf '6.6.147\n' > "$tmp/t1/etc/tarkin/kernel-release"
  printf 'fw' > "$tmp/t1/lib/firmware/updates/mediatek/x.bin"
  FAILED=0; CHECKS=0
  tree_check "$tmp/t1" >/dev/null 2>&1
  rc=$?
  if (( rc == 0 )); then ok "self-test: payload under /lib is accepted"; else bad "self-test: payload under /lib was rejected"; fi

  # (e) the phase-7 defect (payload only under /usr/lib) is refused
  mkdir -p "$tmp/t2/usr/lib/modules/6.6.147" "$tmp/t2/usr/lib/firmware/updates" \
           "$tmp/t2/lib" "$tmp/t2/etc/tarkin"
  printf '6.6.147\n' > "$tmp/t2/etc/tarkin/kernel-release"
  FAILED=0; CHECKS=0
  tree_check "$tmp/t2" >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then ok "self-test: payload only under /usr/lib is refused"; else bad "self-test: payload only under /usr/lib was accepted"; fi

  # (f) a dangling /lib symlink is refused
  mkdir -p "$tmp/t3"
  ln -s usr/lib "$tmp/t3/lib"
  FAILED=0; CHECKS=0
  tree_check "$tmp/t3" >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then ok "self-test: a dangling /lib symlink is refused"; else bad "self-test: a dangling /lib symlink was accepted"; fi

  # (g) a usr-merged tree (real /lib -> usr/lib) passes
  mkdir -p "$tmp/t4/usr/lib/modules/6.6.147" "$tmp/t4/usr/lib/firmware/updates"
  ln -s usr/lib "$tmp/t4/lib"
  FAILED=0; CHECKS=0
  tree_check "$tmp/t4" >/dev/null 2>&1
  rc=$?
  if (( rc == 0 )); then ok "self-test: a usr-merged tree is accepted"; else bad "self-test: a usr-merged tree was rejected"; fi

  # (h) the docs check passes on this repository
  FAILED=0; CHECKS=0
  docs_check "$ROOT" >/dev/null 2>&1
  rc=$?
  if (( rc == 0 )); then ok "self-test: the phase-7 documents pass their own consistency check"; else bad "self-test: the phase-7 documents fail their own consistency check"; fi

  printf '\n== %d checks, %d failed\n' "$CHECKS" "$FAILED"
  return $(( FAILED > 0 ? 1 : 0 ))
}

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }

main() {
  [[ $# -ge 1 ]] || { usage >&2; exit 2; }
  local mode="$1"; shift || true
  case "$mode" in
    --fit)        fit_check "${1:-}" ;;
    --tree)       tree_check "${1:-}" ;;
    --image)      image_check "${1:-}" ;;
    --tools)      tools_check "${1:-none}" ;;
    --tree-modules) tree_modules_check "${1:-}" "${2:-}" ;;
    --docs)       docs_check "${1:-$ROOT}" ;;
    --self-test)  self_test ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; exit 2 ;;
  esac
}

main "$@"
