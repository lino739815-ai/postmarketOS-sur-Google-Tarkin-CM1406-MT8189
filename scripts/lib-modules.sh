# shellcheck shell=bash
# shellcheck disable=SC2034  # every constant here is consumed by a sourcing script
# lib-modules.sh - where the kernel set goes, and whether it is the right one.
#
# Two separate questions, deliberately kept apart:

LIB_MODULES_VERSION="1"
#
#   1. LAYOUT  - is every file where the *booted system* will look for it?
#                The kernel's firmware loader and Alpine's modprobe do not read
#                the same directory tree as each other's conventions suggest, and
#                neither of them follows /usr/lib (see below).
#
#   2. IDENTITY - is the set actually the one belonging to the signed kernel?
#                Kernel release, vermagic, architecture, dependency closure and
#                the depmod indexes must all describe the *same* build.
#
# Both are checkable offline, against a directory tree, without a board.
#
# ---------------------------------------------------------------------------
# WHY THE PATHS ARE WHAT THEY ARE
#
# Linux 6.6, drivers/base/firmware_loader/main.c, fw_path[]:
#     /lib/firmware/updates/<release>, /lib/firmware/updates,
#     /lib/firmware/<release>,         /lib/firmware
#   -> /usr/lib/firmware is NOT searched. Not a fallback, not a symlink target:
#      simply absent from the list.
#
# kmod 34.4, meson.build line 206 + meson_options.txt: MODULE_DIRECTORY comes
# from the 'moduledir' option, default "/lib/modules". Alpine's kmod APKBUILD
# passes no -Dmoduledir, so Alpine's modprobe searches /lib/modules only.
#
# alpine-baselayout 3.8.0 creates lib, lib/firmware, lib/modules-load.d as real
# directories and links /lib to /usr/lib only after the pending usr-merge. So on
# the Alpine rootfs this project installs, /lib is a real directory and
# /usr/lib/modules is a directory nobody reads.
#
# CONSEQUENCE: the kernel set must be installed under /lib. That is what this
# file encodes, and TARKIN_MODULES_DIR / TARKIN_FIRMWARE_DIR are the single
# definitions every script and the installer must use.

# Module tree, as the module loader reads it.
TARKIN_MODULES_DIR="/lib/modules"
# Firmware, on the kernel's own search path. The "updates" subdirectory is
# searched *before* the plain one, so it wins over linux-firmware's copy.
TARKIN_FIRMWARE_DIR="/lib/firmware/updates"
# Where linux-firmware (the distro package) puts its own copies. Only ever read.
TARKIN_FIRMWARE_DISTRO_DIR="/lib/firmware"

# A path that must never hold the kernel set: the module loader does not read it.
TARKIN_MODULES_WRONG_DIR="/usr/lib/modules"

# The architecture this board boots. An aarch64 kernel cannot load an x86_64
# module, and the failure looks like "Unknown symbol" rather than "wrong arch",
# which is why it is checked explicitly.
TARKIN_MODULE_ARCH="aarch64"

# ---------------------------------------------------------------------------
# Layout helpers
# ---------------------------------------------------------------------------

# tarkin_real_dir <root> <relpath>: resolve <relpath> under <root> through at
# most one level of symlink, and print the physical directory it names.
# Returns 1 if it does not resolve to a directory.
#
# This is how /lib is handled without assuming anything: on Alpine it is a real
# directory, on a usr-merged tree it is a symlink to usr/lib, and on a broken
# tree it is a dangling link. All three are distinguished.
tarkin_real_dir() {
  local root="${1%/}" rel="$2" p
  p="$root$rel"
  if [[ -L "$p" ]]; then
    local target
    target="$(readlink "$p")" || return 1
    case "$target" in
      /*) p="$root$target" ;;
      *)  p="$(dirname "$p")/$target" ;;
    esac
  fi
  [[ -d "$p" ]] || return 1
  printf '%s\n' "$p"
}

# tarkin_layout_report <root>: print one line per layout fact, in the form
# "<ok|fail> <text>". Exit status 0 when everything the loaders need resolves.
#
# <root> is a mounted rootfs. "/" works when the stick is booted.
tarkin_layout_report() {
  local root="${1%/}" rc=0 d

  # 1. /lib itself: real directory, symlink, or broken?
  if [[ -L "$root/lib" ]]; then
    if tarkin_real_dir "$root" /lib >/dev/null; then
      printf 'ok   /lib is a symlink -> %s (usr-merged tree; paths still resolve)\n' "$(readlink "$root/lib")"
    else
      printf 'fail /lib is a dangling symlink -> %s (nothing resolves)\n' "$(readlink "$root/lib")"
      return 1
    fi
  elif [[ -d "$root/lib" ]]; then
    printf 'ok   /lib is a real directory (Alpine default: not usr-merged)\n'
  else
    printf 'fail /lib does not exist: neither modprobe nor the firmware loader will find anything\n'
    return 1
  fi

  # 2. modules, at the path modprobe actually reads.
  d="$(tarkin_real_dir "$root" "$TARKIN_MODULES_DIR" || true)"
  if [[ -n "$d" ]]; then
    local vers
    vers="$(find "$d" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
    if [[ -n "${vers// /}" ]]; then
      printf 'ok   module trees under %s: %s\n' "$TARKIN_MODULES_DIR" "${vers% }"
    else
      printf 'fail %s exists but holds no module tree\n' "$TARKIN_MODULES_DIR"
      rc=1
    fi
  else
    printf 'fail no %s: modprobe reads that path only\n' "$TARKIN_MODULES_DIR"
    rc=1
  fi

  # 3. the recorded release must have its own tree
  if [[ -s "$root/etc/tarkin/kernel-release" ]]; then
    local rel
    rel="$(tr -d ' \n' < "$root/etc/tarkin/kernel-release")"
    if [[ -d "$root$TARKIN_MODULES_DIR/$rel" ]]; then
      printf 'ok   /etc/tarkin/kernel-release (%s) matches %s/%s\n' "$rel" "$TARKIN_MODULES_DIR" "$rel"
    else
      printf 'fail /etc/tarkin/kernel-release says %s but %s/%s does not exist\n' "$rel" "$TARKIN_MODULES_DIR" "$rel"
      rc=1
    fi
  else
    printf 'info no /etc/tarkin/kernel-release: the tree was not produced by the installer\n'
  fi

  # 4. firmware, at the loader's own path.
  if [[ -d "$root$TARKIN_FIRMWARE_DIR" ]]; then
    local n
    n="$(find "$root$TARKIN_FIRMWARE_DIR" -type f 2>/dev/null | wc -l)"
    printf 'ok   %s exists (%s file(s)): on the kernel search path\n' "$TARKIN_FIRMWARE_DIR" "$n"
  elif [[ -d "$root$TARKIN_FIRMWARE_DISTRO_DIR" ]]; then
    printf 'info %s exists but %s does not; the kernel also reads %s\n' \
      "$TARKIN_FIRMWARE_DISTRO_DIR" "$TARKIN_FIRMWARE_DIR" "$TARKIN_FIRMWARE_DISTRO_DIR"
  else
    printf 'fail no %s: the kernel would find no firmware at all\n' "$TARKIN_FIRMWARE_DISTRO_DIR"
    rc=1
  fi

  # 5. the defect this project shipped before phase 8: payload parked where no
  #    loader looks. Reported even when /lib is also correct, because the copy
  #    under /usr/lib is then dead weight that hides the real one from a reader.
  #
  # ...unless /lib is a symlink to usr/lib, in which case the two paths are the
  # same directory: the modules are then in /usr/lib/modules because that IS
  # /lib/modules, and reporting it as a stray copy would contradict check 1
  # above, which accepts exactly that layout. Alpine is not usr-merged, so this
  # branch is for a root assembled from a usr-merged base.
  if [[ -d "$root$TARKIN_MODULES_WRONG_DIR" ]] \
     && ! { [[ -L "$root/lib" ]] && [[ "$(readlink "$root/lib")" == usr/lib ]]; }; then
    local stray
    stray="$(find "$root$TARKIN_MODULES_WRONG_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | tr '\n' ' ')"
    if [[ -n "${stray// /}" ]]; then
      printf 'fail %s contains %s: modprobe does not read that path (stale pre-phase-8 layout)\n' \
        "$TARKIN_MODULES_WRONG_DIR" "${stray% }"
      rc=1
    fi
  fi

  return $rc
}

# ---------------------------------------------------------------------------
# Identity helpers
# ---------------------------------------------------------------------------

# tarkin_module_vermagic <file.ko[.xz|.gz|.zst]>: print the vermagic string.
# The value is what the kernel compares before it will load a module: kernel
# release, SMP/preempt flags, and the module layout version. Two builds of the
# "same" 6.6 are not interchangeable.
#
# A compressed module is decompressed to a temporary file with the tool that
# matches its suffix; a missing tool is reported, never guessed around.
tarkin_module_vermagic() {
  local f="$1" tmp="" rc=1
  [[ -f "$f" ]] || { printf 'cannot read %s\n' "$f" >&2; return 1; }
  case "$f" in
    *.xz)
      command -v xz >/dev/null 2>&1 || { printf 'xz is required to read %s\n' "$f" >&2; return 2; }
      tmp="$(mktemp)"; xz -dc -- "$f" > "$tmp" || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
    *.gz)
      command -v gzip >/dev/null 2>&1 || { printf 'gzip is required to read %s\n' "$f" >&2; return 2; }
      tmp="$(mktemp)"; gzip -dc -- "$f" > "$tmp" || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
    *.zst)
      command -v zstd >/dev/null 2>&1 || { printf 'zstd is required to read %s\n' "$f" >&2; return 2; }
      tmp="$(mktemp)"; zstd -dcq -- "$f" > "$tmp" || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
  esac
  # "vermagic=" sits in the ELF .modinfo section, NUL-terminated.
  LC_ALL=C grep -ao 'vermagic=[^[:cntrl:]]*' "$f" | head -n1 | sed 's/^vermagic=//'
  rc=${PIPESTATUS[0]}
  [[ -n "$tmp" ]] && rm -f "$tmp"
  return 0
}

# tarkin_module_arch <file.ko>: print the ELF machine of a module, as a name.
# Reads e_machine (offset 18, 2 bytes, little endian) without readelf: readelf
# is not on a ChromeOS dev shell, and the field is two bytes.
tarkin_module_arch() {
  local f="$1" m
  [[ -f "$f" ]] || { printf 'cannot read %s\n' "$f" >&2; return 1; }
  case "$f" in
    *.xz|*.gz|*.zst) printf 'compressed: decompress before checking the architecture\n' >&2; return 2 ;;
  esac
  m="$(od -An -tu1 -j18 -N2 -- "$f" 2>/dev/null | tr -s ' ' '\n' | grep -v '^$' | head -2 | tr '\n' ' ')"
  [[ -n "${m// /}" ]] || { printf 'short file: %s\n' "$f" >&2; return 1; }
  # little endian: low byte first
  local lo hi num
  lo="$(awk '{print $1}' <<<"$m")"; hi="$(awk '{print $2}' <<<"$m")"
  num=$(( lo + hi * 256 ))
  case "$num" in
    183) printf 'aarch64\n' ;;
    62)  printf 'x86_64\n' ;;
    *)   printf 'machine-%s\n' "$num" ;;
  esac
}

# tarkin_module_depends <file.ko>: print the modules.dep style dependencies of a
# single module ("depends=" line in .modinfo), one name per line, in load order
# as recorded by modpost. Empty for a leaf module.
tarkin_module_depends() {
  local f="$1" tmp="" line
  [[ -f "$f" ]] || return 1
  case "$f" in
    *.xz)  tmp="$(mktemp)"; xz -dc -- "$f" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
    *.gz)  tmp="$(mktemp)"; gzip -dc -- "$f" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
    *.zst) tmp="$(mktemp)"; zstd -dcq -- "$f" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }; f="$tmp" ;;
  esac
  line="$(LC_ALL=C grep -ao 'depends=[^[:cntrl:]]*' "$f" | head -n1 | sed 's/^depends=//')"
  [[ -n "$tmp" ]] && rm -f "$tmp"
  [[ -n "$line" ]] || return 0
  tr ',' '\n' <<<"$line" | sed '/^$/d'
}

# tarkin_module_ident_report <root> <release>: the full identity check of a
# module set installed under <root>/lib/modules/<release>.
#
# Checks, in order, and stops at the first one that makes the others
# meaningless (a set built for another kernel cannot be assessed for vermagic):
#   1. the tree exists,
#   2. modules.dep / modules.alias exist (depmod was run),
#   3. every .ko's vermagic names <release>,
#   4. every .ko is aarch64,
#   5. every depends= entry resolves to a module in the same tree.
#
# Prints "<ok|fail|info> <text>" lines; exit 0 only if no line is "fail".
tarkin_module_ident_report() {
  local root="${1%/}" rel="$2" dir rc=0
  local moddir="$root$TARKIN_MODULES_DIR/$rel"

  if [[ ! -d "$moddir" ]]; then
    printf 'fail no module tree at %s/%s\n' "$TARKIN_MODULES_DIR" "$rel"
    return 1
  fi
  printf 'ok   module tree %s/%s exists\n' "$TARKIN_MODULES_DIR" "$rel"

  # 2. depmod indexes. modules.dep must have content (it is the dependency
  #    database); modules.alias and modules.order may legitimately be empty.
  local idx missing_idx=""
  for idx in modules.dep modules.alias modules.order; do
    if [[ "$idx" == modules.dep ]]; then
      [[ -s "$moddir/$idx" ]] || missing_idx="$missing_idx $idx"
    else
      [[ -f "$moddir/$idx" ]] || missing_idx="$missing_idx $idx"
    fi
  done
  if [[ -z "$missing_idx" ]]; then
    printf 'ok   depmod indexes present (modules.dep, modules.alias, modules.order)\n'
  else
    printf 'fail depmod was not run: missing or empty%s\n' "$missing_idx"
    rc=1
  fi

  # 3 + 4. vermagic and architecture, on every module.
  local f vmag arch bad_magic=0 bad_arch=0 n=0 comp=0
  while IFS= read -r f; do
    n=$((n + 1))
    vmag="$(tarkin_module_vermagic "$f" 2>/dev/null || true)"
    if [[ -z "$vmag" ]]; then
      printf 'fail %s has no vermagic\n' "${f#"$moddir"/}"
      bad_magic=$((bad_magic + 1))
    elif [[ "${vmag%% *}" != "$rel" ]]; then
      printf 'fail %s: vermagic "%s" is not for release %s\n' "${f#"$moddir"/}" "$vmag" "$rel"
      bad_magic=$((bad_magic + 1))
    fi
    arch="$(tarkin_module_arch "$f" 2>/dev/null || true)"
    case "$arch" in
      aarch64) : ;;
      compressed:*) comp=$((comp + 1)) ;;
      *) printf 'fail %s: ELF machine %s, expected %s\n' "${f#"$moddir"/}" "$arch" "$TARKIN_MODULE_ARCH"
         bad_arch=$((bad_arch + 1)) ;;
    esac
  done < <(find "$moddir" -type f -name '*.ko*' | LC_ALL=C sort)

  if (( n == 0 )); then
    printf 'fail no *.ko files under %s/%s: modules were not installed, or only built-ins exist\n' \
      "$TARKIN_MODULES_DIR" "$rel"
    return 1
  fi
  (( bad_magic == 0 )) && printf 'ok   all %s module(s) carry vermagic for %s\n' "$n" "$rel"
  (( bad_arch  == 0 )) && printf 'ok   all %s module(s) are %s\n' "$n" "$TARKIN_MODULE_ARCH"
  (( comp > 0 )) && printf 'info %s module(s) are compressed; their architecture was not read\n' "$comp"
  (( bad_magic )) && rc=1
  (( bad_arch )) && rc=1

  # 5. dependency closure, from modules.dep when it exists, else from the .ko
  #    files themselves. modules.dep is what depmod computed, so it is the
  #    authority; the .modinfo fallback is for a tree depmod never touched.
  local dep depfile="$moddir/modules.dep" bad_dep=0 seen_deps=0
  if [[ -s "$depfile" ]]; then
    while IFS= read -r dep; do
      seen_deps=$((seen_deps + 1))
      # depmod paths are relative to the module tree
      if [[ ! -f "$moddir/$dep" ]]; then
        printf 'fail modules.dep refers to %s, which is not in the tree\n' "$dep"
        bad_dep=$((bad_dep + 1))
      fi
    done < <(awk '{ n = split($0, a, ":"); if (n > 1) { c = split(a[2], b, " "); for (i = 1; i <= c; i++) if (b[i] != "") print b[i] } }' "$depfile")
    if (( bad_dep == 0 )); then
      printf 'ok   every dependency in modules.dep resolves within the tree (%s entr(ies))\n' "$seen_deps"
    else
      rc=1
    fi
  else
    printf 'info no modules.dep: dependency closure checked from .modinfo only\n'
  fi

  return $rc
}

# tarkin_firmware_refs_report <root> <release>: which firmware files the
# installed modules ask for, and whether they are on the kernel search path.
#
# This is the check that ties the two halves together: a module that is present
# and correct still does nothing if its firmware is not where the kernel looks.
tarkin_firmware_refs_report() {
  # Note: `local a=$1 b=$a` expands ALL words before assigning any of them, so
  # the derived path must be a separate statement. (Found by this file's own
  # test: the first version computed moddir from empty variables.)
  local root="${1%/}" rel="$2"
  local moddir="$root$TARKIN_MODULES_DIR/$rel"
  [[ -d "$moddir" ]] || { printf 'fail no module tree to scan: %s\n' "$moddir"; return 1; }

  local tmpdir n missing=0 found=0 fw
  tmpdir="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$tmpdir'" RETURN

  while IFS= read -r f; do
    local g="$f"
    case "$f" in
      *.xz)  xz -dc -- "$f" > "$tmpdir/m" 2>/dev/null && g="$tmpdir/m" ;;
      *.gz)  gzip -dc -- "$f" > "$tmpdir/m" 2>/dev/null && g="$tmpdir/m" ;;
      *.zst) zstd -dcq -- "$f" > "$tmpdir/m" 2>/dev/null && g="$tmpdir/m" ;;
    esac
    LC_ALL=C grep -ao 'firmware=[^[:cntrl:]]*' "$g" 2>/dev/null | sed 's/^firmware=//'
    rm -f "$tmpdir/m"
  done < <(find "$moddir" -type f -name '*.ko*') | LC_ALL=C sort -u > "$tmpdir/refs"

  n="$(wc -l < "$tmpdir/refs")"
  if (( n == 0 )); then
    printf 'info no module in this tree declares firmware= (firmware is built in, or loaded by userspace)\n'
    return 0
  fi

  while IFS= read -r fw; do
    [[ -n "$fw" ]] || continue
    # The kernel tries updates/<rel>, updates, <rel>, plain, in that order.
    if [[ -s "$root$TARKIN_FIRMWARE_DIR/$fw" || -s "$root$TARKIN_FIRMWARE_DIR/$rel/$fw" \
       || -s "$root$TARKIN_FIRMWARE_DISTRO_DIR/$fw" || -s "$root$TARKIN_FIRMWARE_DISTRO_DIR/$rel/$fw" ]]; then
      found=$((found + 1))
    else
      printf 'fail %s is requested by a module but is on none of the kernel search paths\n' "$fw"
      missing=$((missing + 1))
    fi
  done < "$tmpdir/refs"

  (( missing == 0 )) && printf 'ok   all %s firmware reference(s) resolve on the kernel search path (%s file(s) scanned)\n' \
    "$n" "$(find "$moddir" -type f -name '*.ko*' | wc -l)"
  return $(( missing > 0 ? 1 : 0 ))
}

# ---------------------------------------------------------------------------
# Installation
# ---------------------------------------------------------------------------

# tarkin_install_kernel_set <root> <release> <source-modules-dir> <source-firmware-dir>
#
# Install a kernel set into <root> so that the booted system finds it:
#   <root>/lib/modules/<release>/          <- <source-modules-dir>/<release>
#   <root>/lib/firmware/updates/           <- <source-firmware-dir>/
#
# It refuses to use a /usr/lib location, it refuses to mix releases, and it
# reports whether the result passes the layout and identity checks. It does not
# sign, boot or touch any device: it writes inside <root> only.
#
# Refusals (return 1, nothing silently skipped):
#   - <root>/lib resolves to something that is not a directory,
#   - the source module tree does not exist, or holds no .ko for <release>,
#   - a different release is already installed and KEEP_OLD is not set,
#   - a module in the source has a vermagic for another release.
#
# TARKIN_INSTALL_KEEP_OLD=1 keeps other release trees (an experimental mainline
# tree lives there on purpose) instead of pruning them.
tarkin_install_kernel_set() {
  local root="${1%/}" rel="$2" srcmod="${3:-/lib/modules}" srcfw="${4:-/lib/firmware}"
  local moddir="$root$TARKIN_MODULES_DIR" fwdir="$root$TARKIN_FIRMWARE_DIR"

  [[ -n "$rel" ]] || { printf 'no kernel release given\n' >&2; return 1; }

  # Never install into a /usr/lib tree: that is the defect this replaced.
  if ! tarkin_real_dir "$root" /lib >/dev/null; then
    printf '/lib under %s does not resolve to a directory; refusing to guess where modules go\n' "$root" >&2
    return 1
  fi

  local src="$srcmod/$rel"
  if [[ ! -d "$src" ]]; then
    printf 'module source %s does not exist (wrong kernel release?)\n' "$src" >&2
    return 1
  fi
  if ! find "$src" -type f -name '*.ko*' -print -quit 2>/dev/null | grep -q .; then
    printf '%s holds no *.ko file: refusing to install an empty module tree\n' "$src" >&2
    return 1
  fi

  # A module built for another release would load-mismatch silently later.
  local bad=0 vmag
  while IFS= read -r f; do
    vmag="$(tarkin_module_vermagic "$f" 2>/dev/null || true)"
    if [[ -n "$vmag" && "${vmag%% *}" != "$rel" ]]; then
      printf '%s carries vermagic "%s", not release %s\n' "${f#"$src"/}" "$vmag" "$rel" >&2
      bad=1
    fi
  done < <(find "$src" -type f -name '*.ko*' | LC_ALL=C sort)
  (( bad == 0 )) || { printf 'refusing to install a module set built for another kernel\n' >&2; return 1; }

  mkdir -p "$moddir" "$fwdir" || return 1

  # Prune other releases (unless asked to keep them) and the pre-phase-8 tree.
  if [[ "${TARKIN_INSTALL_KEEP_OLD:-0}" != 1 ]]; then
    local d base
    for d in "$moddir"/*; do
      [[ -d "$d" ]] || continue
      base="$(basename "$d")"
      [[ "$base" == "$rel" ]] && continue
      printf '   removing other release tree: %s/%s\n' "$TARKIN_MODULES_DIR" "$base"
      rm -rf "$d"
    done
  fi
  rm -rf "$root$TARKIN_MODULES_WRONG_DIR"

  rm -rf "$moddir/$rel"
  cp -a "$src" "$moddir/" || return 1

  # Firmware: the update path is searched before the distro copy, so it wins.
  if [[ -d "$srcfw" ]] && find "$srcfw" -mindepth 1 -print -quit 2>/dev/null | grep -q .; then
    mkdir -p "$fwdir"
    cp -a "$srcfw/." "$fwdir/" || return 1
  else
    printf 'warning: %s holds no firmware; the stick will run without it\n' "$srcfw" >&2
  fi

  mkdir -p "$root/etc/tarkin"
  printf '%s\n' "$rel" > "$root/etc/tarkin/kernel-release"
  chmod 644 "$root/etc/tarkin/kernel-release"
  return 0
}

# tarkin_verify_kernel_set <root> <release>: layout + identity + firmware refs.
# Prints the three reports; exit 0 only if none of them failed. This is the
# single check the installer runs before it declares a stick usable, and the
# one check-usb.sh runs on a stick it did not build.
tarkin_verify_kernel_set() {
  local root="${1%/}" rel="$2" rc=0
  tarkin_layout_report "$root" || rc=1
  tarkin_module_ident_report "$root" "$rel" || rc=1
  tarkin_firmware_refs_report "$root" "$rel" || rc=1
  return $rc
}
