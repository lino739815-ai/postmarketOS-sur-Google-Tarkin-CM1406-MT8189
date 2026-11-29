#!/bin/bash
# boot-architecture.sh - read-only consistency checks for the phase-7 boot design.
#
# Usage:
#   bash scripts/validate/boot-architecture.sh --fit  <its-or-json>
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
  norm="$(tr '\n' ' ' < "$file" | sed 's/[{};]/&\n/g')"

  local report rc
  report="$(awk '
    BEGIN { depth = 0 }
    /^[[:space:]]*[^=]*\{[[:space:]]*$/ {
      name = $0
      sub(/^[[:space:]]*/, "", name)
      sub(/[[:space:]]*\{[[:space:]]*$/, "", name)
      gsub(/[[:space:],]/, "", name)
      depth++
      stack[depth] = name
      next
    }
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
        if (p ~ /\/images\/[^\/]+$/ && ((p, "compression") in prop)) {
          iname = p; sub(/.*\//, "", iname)
          printf "COMP %s %s\n", iname, prop[p, "compression"]
        }
      }
      if (!seen_cfg) printf "FAIL no configurations node: depthcharge ranks configs by compatible\n"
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
      FAIL) bad "$a $b" ;;
      INFO) info "$a $b" ;;
      COMP)
        case "$b" in
          none|lzma|lz4) ok "image '$a' compression '$b' is supported by depthcharge" ;;
          *) bad "image '$a' compression '$b' is NOT supported by depthcharge (only none, lzma, lz4; gzip in particular is invalid)" ;;
        esac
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
    --docs)       docs_check "${1:-$ROOT}" ;;
    --self-test)  self_test ;;
    -h|--help)    usage; exit 0 ;;
    *)            usage >&2; exit 2 ;;
  esac
}

main "$@"
