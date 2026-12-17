#!/usr/bin/env bash
# build-freeswitch-1.11.5.sh - FreeSWITCH v1.11.5 + private libraries + mod_kazoo for Kazoo 4.4, Debian 13.
#
# The v1.11.5 build. FreeSWITCH v1.11.4 has its own guide and script
# (build-freeswitch-1.11.4.sh): it bundles libsrtp and has lower library floors.
#
# project_id: 5a3e63e4-08e9-49f2-85df-f35252825779
# thread_id: 5f6acf3c-a55f-4227-b48b-9da695e058b8
#
# Installs one self-contained build into /usr/local/freeswitch-<version>, with its
# own copies of libks, sofia-sip, spandsp, signalwire-c and libsrtp2 in deps/,
# Kazoo's FreeSWITCH config, and a systemd template unit freeswitch@.service.
# It never touches another version's folder and never starts or stops a service.
#
# Usage (as root):
#   ./build-freeswitch-1.11.5.sh [options] [section ...]
#
#   No section: run every section in order.
#   Sections:   packages deps source configure build sounds check config service
#   Options:
#     --from SECTION   run SECTION and every section after it
#     --no-packages    skip apt install            (INSTALL_APT=0)
#     --no-sounds      skip sounds and hold music  (INSTALL_SOUNDS=0)
#     --no-config      skip Kazoo's config         (INSTALL_CONFIG=0)
#     --no-service     skip user + systemd unit    (INSTALL_SERVICE=0)
#     --force-deps     rebuild libraries even if installed      (FORCE_DEPS=1)
#     --force-config   replace an existing config; the old one is
#                      kept as conf.bak-<date>                  (FORCE_CONFIG=1)
#     --list           list the sections and exit
#     -h, --help       show this help
#   A section named on the command line runs even if a --no-* flag would skip it.
#
# Examples:
#   ./build-freeswitch-1.11.5.sh                         # full build of v1.11.5
#   ./build-freeswitch-1.11.5.sh --no-config             # everything but Kazoo's config
#   ./build-freeswitch-1.11.5.sh config                  # (re)apply Kazoo's config only
#   ./build-freeswitch-1.11.5.sh --force-config config   # replace the config, keeping a backup
#   ./build-freeswitch-1.11.5.sh --from build            # build, install and the rest
#   PREV_FSROOT=/usr/local/freeswitch-1.11.4 ./build-freeswitch-1.11.5.sh   # reuse 1.11.4's conf + sounds
#
# Safe to re-run: clones are reused, libraries already installed are skipped,
# and an existing Kazoo config is left alone unless --force-config is given.

set -Eeuo pipefail

# ---- Settings (override any of them from the environment) -------------------
: "${FSVER:=v1.11.5}"                         # FreeSWITCH tag
: "${KERL_OTP:=/root/erlang/27.3.4.20}"       # kerl install; same Erlang as the Kazoo node

: "${LIBKS_TAG:=v2.1.0}"                      # v1.11.5 needs libks2 >= 2.0.11
: "${SOFIA_TAG:=v1.13.20}"                    # v1.11.5 needs sofia-sip-ua >= 1.13.20
: "${SPANDSP_TAG:=v3.1.2}"                    # >= 3.1.1
: "${SWC_TAG:=v2.0.7}"                        # signalwire-c; >= 2.0.0
: "${LIBSRTP_TAG:=v2.8.3}"                    # v1.11.5 no longer bundles libsrtp; needs libsrtp2 >= 2.1.0
# libbacktrace (crash backtraces in libks): cloned into libs/ at this commit, and libks's
# build pointed at that clone instead of GitHub master. Commit of 3 Sep 2026.
# Empty = the repository's default branch at clone time.
: "${LIBBACKTRACE_REF:=0b9b49cf4a2c9229fc052d6716e1528b2f23e91a}"

: "${MOD_KAZOO_URL:=https://github.com/openkazoo/freeswitch-mod_kazoo.git}"
# OpenKazoo's 4.4 branch at its head on 17 Dec 2026 (commit of 23 May 2026), the same
# commit the v1.11.4 build used and tested. A branch name (MOD_KAZOO_REF=4.4) follows it.
: "${MOD_KAZOO_REF:=366c446941cf63f76f965607baa5c78d2d673e56}"
: "${MOD_KAZOO_BRANCH:=4.4}"                  # branch to compare the pin with: a warning lists any newer commits
: "${KAZOO_CONFIGS_URL:=https://github.com/2600hz/kazoo-configs-freeswitch.git}"
: "${KAZOO_CONFIGS_REF:=4.3}"

: "${KAZOO_COOKIE:=kazoo_dev_cookie}"         # must match the Kazoo node
: "${KAZOO_SHORTNAME:=auto}"                  # true | false | auto (false if hostname has a dot)
: "${PREV_FSROOT:=}"                          # copy conf/ and sounds/ from this build instead

: "${INSTALL_APT:=1}"                         # 1 = apt install build dependencies
: "${INSTALL_SOUNDS:=1}"                      # 1 = sounds + hold music (or copy from PREV_FSROOT)
: "${INSTALL_CONFIG:=1}"                      # 1 = install Kazoo's FreeSWITCH config
: "${INSTALL_SERVICE:=1}"                     # 1 = freeswitch user + freeswitch@.service
: "${FORCE_DEPS:=0}"                          # 1 = rebuild libraries even if installed
: "${FORCE_CONFIG:=0}"                        # 1 = replace an existing config (backed up first)
: "${JOBS:=$(nproc)}"

# Known commit of each pinned tag, as <checkout folder>@<tag> (checked with
# git ls-remote on 17 Dec 2026). After checkout the script stops if a listed tag
# points anywhere else (a re-pointed tag). Tags not listed are not checked; the
# commit is printed so you can add it here.
declare -A PINNED_COMMITS=(
  [freeswitch@v1.11.5]=4bd5e8085484b876ef69813d75bc73bbebf660cb
  [libks@v2.1.0]=e0d99b6cce169718903753fb183a9e3bff6700b6
  [sofia-sip@v1.13.20]=32d723dd1877f00ac8fa119b2544a97c460593e2
  [spandsp@v3.1.2]=8a1ca58291c9d8bd2f5adf1f86f1e2d56f7b3b0d
  [signalwire-c@v2.0.7]=37b5c560478a9345d2bd709b1299829cbc2979ec
  [libsrtp@v2.8.3]=64e5ecf17f546428a3ecd23851489a959a8ba0dd
)

# Modules Kazoo's FreeSWITCH config loads; enabled in modules.conf.
KAZOO_MODULES=(mod_av mod_conference mod_expr mod_http_cache mod_spandsp
               mod_g723_1 mod_amr mod_opus mod_sndfile mod_local_stream
               mod_tone_stream mod_shout mod_flite mod_say_en mod_loopback
               mod_event_socket mod_sofia)
# Also enabled for uses beyond Kazoo; Kazoo's config doesn't load them.
EXTRA_MODULES=(mod_lua mod_verto mod_pgsql)
# Always switched off. Both need an external library FreeSWITCH no longer bundles
# (libilbc, libg7221) and neither codec is needed: iLBC, and Polycom's
# G.722.1/Siren (mod_siren; G.722 itself comes from mod_spandsp). Kazoo's config
# loads both, so the config section drops their load lines.
DISABLE_MODULES=(mod_ilbc mod_siren)

# libsrtp2-dev is deliberately absent: Debian's libsrtp2 is built with NSS, which is
# much slower under many concurrent SRTP legs. The deps section builds an OpenSSL one.
APT_PACKAGES=(build-essential cmake automake autoconf libtool-bin pkg-config git wget
  libssl-dev zlib1g-dev libdb-dev libncurses-dev libexpat1-dev libgdbm-dev bison
  libtpl-dev libtiff-dev uuid-dev libpcre2-dev libedit-dev libsqlite3-dev
  libcurl4-openssl-dev nasm libogg-dev libspeex-dev libspeexdsp-dev libldns-dev
  libopus-dev libsndfile1-dev libflac-dev libvorbis-dev
  libshout3-dev libmpg123-dev libmp3lame-dev
  libminiupnpc-dev libnatpmp-dev libjpeg-dev libpng-dev libpq-dev flite1-dev liblua5.3-dev unixodbc-dev
  libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev)

# Sections in run order, and the flag that can skip each one (none = always runs).
SECTIONS=(packages deps source configure build sounds check config service)
declare -A SKIP_FLAG=([packages]=INSTALL_APT [sounds]=INSTALL_SOUNDS
                      [config]=INSTALL_CONFIG [service]=INSTALL_SERVICE)

# ---- Helpers -----------------------------------------------------------------
WARNINGS=()
log()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; WARNINGS+=("$*"); }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
trap 'printf "ERROR: failed at line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

usage() { sed -n '/^# Usage/,/^# Safe to re-run/p' "$0" | sed 's/^# \{0,1\}//'; }

# Clone URL at REF into DIR, or bring an existing clone to REF. If PINNED_COMMITS
# lists <basename DIR>@REF, the checkout must be at that commit.
clone_at() {
  local url=$1 ref=$2 dir=$3 name head want
  if [ -d "$dir/.git" ]; then
    git -C "$dir" remote set-url origin "$url"      # follow a changed URL
    git -C "$dir" fetch --quiet --tags --force origin
    git -C "$dir" remote set-head origin --auto >/dev/null
  else
    git clone --quiet "$url" "$dir"
  fi
  # No ref given: use the repository's default branch.
  [ -n "$ref" ] || ref=$(git -C "$dir" symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')
  git -C "$dir" -c advice.detachedHead=false checkout --quiet "$ref"
  # A branch checkout may be behind origin; fast-forward it.
  if git -C "$dir" symbolic-ref -q HEAD >/dev/null; then
    git -C "$dir" merge --quiet --ff-only "origin/$ref"
  fi
  name=$(basename "$dir")
  head=$(git -C "$dir" rev-parse HEAD)
  want=${PINNED_COMMITS[$name@$ref]:-}
  if [ -n "$want" ] && [ "$head" != "$want" ]; then
    die "$name $ref is at commit $head, but is pinned to $want: the tag was moved upstream. Check why before building."
  fi
  printf '    %s at %s (%s%s)\n' "$name" "$ref" "${head:0:12}" "${want:+, matches pinned commit}"
}

have_pc() { [ "$FORCE_DEPS" != 1 ] && [ -f "$FSDEPS/lib/pkgconfig/$1.pc" ]; }

need() {   # need PATH MESSAGE: stop if an earlier section hasn't produced PATH
  [ -e "$1" ] || die "$2"
}

# Load lines in modules.conf.xml for modules that aren't in $FSROOT/mod.
# prune_loads FILE remove|report
prune_loads() {
  local file=$1 mode=$2 m
  [ -f "$file" ] || return 0
  for m in $(grep -oE '^[[:space:]]*<load module="mod_[a-z0-9_]+"' "$file" | grep -oE 'mod_[a-z0-9_]+' || true); do
    [ ! -f "$FSROOT/mod/$m.so" ] || continue
    if [ "$mode" = remove ]; then
      sed -i -E "/^[[:space:]]*<load module=\"$m\"[[:space:]]*\/>/d" "$file"
      warn "$m isn't built; removed its load line from $(basename "$file")"
    else
      warn "$(basename "$file") loads $m, which isn't built; FreeSWITCH will log a load error for it"
    fi
  done
}

# ---- Setup shared by every section --------------------------------------------
prepare() {
  FSV=${FSVER#v}
  FSROOT=/usr/local/freeswitch-$FSV
  FSDEPS=$FSROOT/deps
  FSSRC=/usr/src/fs-$FSV
  FS_LDFLAGS="-Wl,-rpath,$FSDEPS/lib -Wl,--disable-new-dtags"
  if [ "$KAZOO_SHORTNAME" = auto ]; then
    case "$(hostname)" in *.*) KAZOO_SHORTNAME=false ;; *) KAZOO_SHORTNAME=true ;; esac
  fi

  [ "$(id -u)" = 0 ] || die "run as root"
  [ -f "$KERL_OTP/activate" ] || die "no kerl install at $KERL_OTP (set KERL_OTP)"
  [ ! -e /etc/ld.so.conf.d/fsdeps.conf ] || \
    warn "/etc/ld.so.conf.d/fsdeps.conf exists (old layout); files without an RPATH may load those libraries. Remove it once the old install is retired."

  mkdir -p "$FSSRC/libs" "$FSDEPS"
  LOGFILE=$FSSRC/build-$(date +%Y%m%d-%H%M%S).log
  exec > >(tee -a "$LOGFILE") 2>&1
  log "FreeSWITCH $FSVER in $FSROOT, sections: ${RUN[*]} (log: $LOGFILE)"

  # kerl's activate script is not written for 'set -u'.
  set +u; . "$KERL_OTP/activate"; set -u
  ERL=$(command -v erl) || die "erl not on PATH after activating $KERL_OTP"
  command -v epmd >/dev/null || die "epmd not on PATH after activating $KERL_OTP"
  printf '    Erlang: %s\n' "$ERL"

  export PKG_CONFIG_PATH=$FSDEPS/lib/pkgconfig
  export CMAKE_PREFIX_PATH=$FSDEPS

  # Settings for later manual work on this build (rebuilding a module, etc.).
  cat > "$FSSRC.env" <<EOF
# Source this before working on FreeSWITCH $FSV by hand: . $FSSRC.env
export KERL_OTP=$KERL_OTP
. \$KERL_OTP/activate
export FSVER=$FSVER FSROOT=$FSROOT FSDEPS=$FSDEPS FSSRC=$FSSRC
export PKG_CONFIG_PATH=\$FSDEPS/lib/pkgconfig CMAKE_PREFIX_PATH=\$FSDEPS
export FS_LDFLAGS="$FS_LDFLAGS"
EOF
}

# ---- 1. Debian packages ------------------------------------------------------
section_packages() {
  log "packages: Debian build dependencies"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${APT_PACKAGES[@]}"
}

# ---- 2. Private libraries ----------------------------------------------------
section_deps() {
  log "deps: libraries into $FSDEPS"
  cd "$FSSRC/libs"
  # libks's build fetches libbacktrace itself (cmake/AddLibBacktrace.cmake), from
  # GitHub master. Clone it here at a pinned commit and point libks at this clone:
  # its fetch step then copies it locally, with no network access.
  # Undo our edit first, so checking out another libks tag can't conflict.
  local btcmake=cmake/AddLibBacktrace.cmake btsrc=$FSSRC/libs/libbacktrace bthead
  if [ -d libks/.git ]; then git -C libks checkout --quiet -- "$btcmake" 2>/dev/null || true; fi
  clone_at https://github.com/signalwire/libks        "$LIBKS_TAG"   libks
  clone_at https://github.com/ianlancetaylor/libbacktrace "$LIBBACKTRACE_REF" libbacktrace
  bthead=$(git -C libbacktrace rev-parse HEAD)
  if grep -q 'GIT_REPOSITORY https://github.com/ianlancetaylor/libbacktrace' "libks/$btcmake" 2>/dev/null; then
    sed -i -e "s#GIT_REPOSITORY https://github.com/ianlancetaylor/libbacktrace.*#GIT_REPOSITORY $btsrc\\n       GIT_TAG $bthead#" \
           "libks/$btcmake"
    echo "    libks builds libbacktrace from $btsrc at $bthead"
  else
    warn "libks/$btcmake doesn't fetch libbacktrace as expected; it may download it from GitHub master"
  fi
  clone_at https://github.com/freeswitch/sofia-sip    "$SOFIA_TAG"   sofia-sip
  clone_at https://github.com/freeswitch/spandsp      "$SPANDSP_TAG" spandsp
  clone_at https://github.com/signalwire/signalwire-c "$SWC_TAG"     signalwire-c
  clone_at https://github.com/cisco/libsrtp           "$LIBSRTP_TAG" libsrtp

  local cmake_args cmake_major pc
  cmake_args=(-DCMAKE_INSTALL_PREFIX="$FSDEPS" -DCMAKE_INSTALL_LIBDIR=lib
              -DCMAKE_INSTALL_RPATH="$FSDEPS/lib"
              -DCMAKE_SHARED_LINKER_FLAGS=-Wl,--disable-new-dtags)
  cmake_major=$(cmake --version | awk 'NR==1 { split($3, v, "."); print v[1] }')
  [ "$cmake_major" -lt 4 ] || cmake_args+=(-DCMAKE_POLICY_VERSION_MINIMUM=3.5)

  if have_pc libks2; then echo "    libks: installed, skipping"; else
    # libks keeps its copy of libbacktrace in external/ and doesn't re-fetch it when the
    # pin changes; remove it so it's always rebuilt from the pinned clone.
    rm -rf libks/external/LibBacktrace
    (cd libks && cmake . "${cmake_args[@]}" -DWITH_LIBBACKTRACE=1 && make -j"$JOBS" && make install)
    local bt=libks/external/LibBacktrace/src/Project_LibBacktrace got
    if got=$(git -C "$bt" rev-parse HEAD 2>/dev/null); then
      echo "    libbacktrace built from $got ($(git -C "$bt" remote get-url origin))"
      [ "$got" = "$bthead" ] || warn "libks built libbacktrace $got, not the pinned clone's $bthead"
    fi
  fi
  if have_pc sofia-sip-ua; then echo "    sofia-sip: installed, skipping"; else
    (cd sofia-sip && ./bootstrap.sh && \
     ./configure --with-pic --with-glib=no --without-doxygen --disable-stun \
                 --prefix="$FSDEPS" LDFLAGS="$FS_LDFLAGS" && \
     make -j"$JOBS" && make install)
  fi
  if have_pc spandsp; then echo "    spandsp: installed, skipping"; else
    (cd spandsp && ./bootstrap.sh && \
     ./configure --with-pic --prefix="$FSDEPS" LDFLAGS="$FS_LDFLAGS" && \
     make -j"$JOBS" && make install)
  fi
  if have_pc signalwire_client2; then echo "    signalwire-c: installed, skipping"; else
    (cd signalwire-c && cmake . "${cmake_args[@]}" && make -j"$JOBS" && make install)
  fi
  # libsrtp2, with OpenSSL as its crypto library (like the copy FreeSWITCH bundled up
  # to 1.11.4), as a shared library. Its configure script is shipped (no bootstrap)
  # and adds -fPIC itself. Only the shared library is built and installed.
  if have_pc libsrtp2; then echo "    libsrtp: installed, skipping"; else
    (cd libsrtp && { [ ! -f Makefile ] || make distclean >/dev/null; } && \
     ./configure --prefix="$FSDEPS" --enable-openssl LDFLAGS="$FS_LDFLAGS" && \
     make -j"$JOBS" shared_library && make install)
    compgen -G "$FSDEPS/lib/libsrtp2.so*" >/dev/null || die "libsrtp2.so wasn't installed into $FSDEPS/lib"
  fi

  for pc in libks2 sofia-sip-ua spandsp signalwire_client2 libsrtp2; do
    need "$FSDEPS/lib/pkgconfig/$pc.pc" "$pc.pc missing from $FSDEPS/lib/pkgconfig"
    printf '    %-20s %s\n' "$pc" "$(pkg-config --modversion "$pc")"
  done
}

# ---- 3. FreeSWITCH source and modules.conf -----------------------------------
# Note when OpenKazoo's mod_kazoo branch has moved past the pinned commit, listing
# the newer commits. clone_at has just fetched, so origin/<branch> is current.
kazoo_branch_news() {
  local dir=$FSSRC/mod_kazoo pin tip ahead
  pin=$(git -C "$dir" rev-parse HEAD)
  if ! tip=$(git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$MOD_KAZOO_BRANCH^{commit}"); then
    warn "mod_kazoo: no $MOD_KAZOO_BRANCH branch at $MOD_KAZOO_URL to compare the pinned commit with"
  elif [ "$pin" = "$tip" ]; then
    echo "    mod_kazoo: at the head of OpenKazoo's $MOD_KAZOO_BRANCH branch (no newer commits)"
  elif git -C "$dir" merge-base --is-ancestor "$pin" "$tip"; then
    ahead=$(git -C "$dir" rev-list --count "$pin..$tip")
    warn "mod_kazoo: OpenKazoo's $MOD_KAZOO_BRANCH branch has moved $ahead commit(s) past the pinned ${pin:0:12}, to ${tip:0:12}. This build still uses the pin; review the commits listed in the source section's output and set MOD_KAZOO_REF to test them."
    echo "    mod_kazoo: newer commits on $MOD_KAZOO_BRANCH (newest first):"
    git -C "$dir" log --format='      %h %cs %s' "$pin..$tip" | head -15
    [ "$ahead" -le 15 ] || echo "      ... and $((ahead - 15)) more"
  else
    warn "mod_kazoo: the pinned ${pin:0:12} isn't on OpenKazoo's $MOD_KAZOO_BRANCH branch (now ${tip:0:12}): the branch was rewritten, or MOD_KAZOO_REF comes from elsewhere. Check before relying on it."
  fi
}

section_source() {
  log "source: FreeSWITCH, mod_kazoo and modules.conf"
  clone_at https://github.com/signalwire/freeswitch "$FSVER"         "$FSSRC/freeswitch"
  clone_at "$MOD_KAZOO_URL"                           "$MOD_KAZOO_REF" "$FSSRC/mod_kazoo"
  kazoo_branch_news

  cd "$FSSRC/freeswitch"
  grep -n -A1 -E 'PKG_CHECK_MODULES\(\[(KS|SPANDSP|SOFIA_SIP|SIGNALWIRE_CLIENT|[A-Z_]*SRTP[A-Z0-9_]*)\]' configure.ac \
    | grep -oE '\[[a-z_0-9-]+ >= [0-9.]+\]' | sed 's/^/    configure.ac requires /' || true

  ./bootstrap.sh -j                      # creates modules.conf only if missing

  # mod_kazoo builds in place from its own checkout (supports a pinned commit).
  # The folder must be named mod_kazoo: FreeSWITCH takes the module name from it.
  sed -i '/mod_kazoo/d' modules.conf
  echo "$FSSRC/mod_kazoo" >> modules.conf

  local m
  for m in "${KAZOO_MODULES[@]}"; do
    sed -i -E "s@^#+[[:space:]]*([a-z0-9_]+/${m})[[:space:]]*\$@\1@" modules.conf
    grep -qE "^[a-z0-9_]+/${m}\$" modules.conf || warn "$m not found in modules.conf; Kazoo's config loads it"
  done
  # mod_lua builds against liblua5.3-dev (LuaJIT or Lua 5.1-5.3, not 5.4); mod_verto needs libks;
  # mod_pgsql needs libpq-dev.
  for m in "${EXTRA_MODULES[@]}"; do
    sed -i -E "s@^#+[[:space:]]*([a-z0-9_]+/${m})[[:space:]]*\$@\1@" modules.conf
    grep -qE "^[a-z0-9_]+/${m}\$" modules.conf || warn "$m not found in modules.conf"
  done
  for m in "${DISABLE_MODULES[@]}"; do
    sed -i -E "s@^([a-z0-9_]+/${m})[[:space:]]*\$@#\1@" modules.conf
  done
}

# ---- 4. Configure ------------------------------------------------------------
section_configure() {
  log "configure"
  need "$FSSRC/freeswitch/configure" "no FreeSWITCH source in $FSSRC/freeswitch: run the source section first"
  need "$FSDEPS/lib/pkgconfig/sofia-sip-ua.pc" "no libraries in $FSDEPS: run the deps section first"
  cd "$FSSRC/freeswitch"
  # --enable-core-odbc-support makes configure stop if unixODBC is missing, instead of
  # silently building without it.
  ./configure --prefix="$FSROOT" --disable-fhs --enable-core-odbc-support \
              --with-erlang="$ERL" LDFLAGS="$FS_LDFLAGS"
}

# ---- 5. Build and install ----------------------------------------------------
section_build() {
  log "build: make and make install"
  need "$FSSRC/freeswitch/config.status" "FreeSWITCH isn't configured: run the configure section first"
  cd "$FSSRC/freeswitch"
  make -j"$JOBS"
  make install

  need "$FSROOT/mod/mod_kazoo.so" "mod_kazoo.so not built: check configure output for Erlang"

  # mod_kazoo publishes its node to epmd; if none is running it runs "epmd -daemon"
  # from $PATH. Ship kerl's epmd (standalone, links only libc) in bin/, which the
  # systemd unit puts on PATH, so this works on hosts without a Kazoo node too.
  local epmd
  epmd=$(readlink -f "$(command -v epmd)")
  install -m 755 "$epmd" "$FSROOT/bin/epmd"
  echo "    copied $epmd to $FSROOT/bin/epmd"
}

# ---- Sounds and hold music ---------------------------------------------------
section_sounds() {
  if [ -n "$PREV_FSROOT" ] && [ -d "$PREV_FSROOT/sounds" ]; then
    log "sounds: copying from $PREV_FSROOT"
    mkdir -p "$FSROOT/sounds"
    cp -a "$PREV_FSROOT/sounds/." "$FSROOT/sounds/"
  else
    log "sounds: downloading sounds and hold music"
    need "$FSSRC/freeswitch/Makefile" "FreeSWITCH isn't configured: run the configure section first"
    (cd "$FSSRC/freeswitch" && make sounds-install moh-install)
  fi
}

# ---- Checks on the installed build -------------------------------------------
# report LABEL ITEM...: list the items under LABEL and add one warning with the count.
report() {
  local label=$1; shift
  [ $# -gt 0 ] || return 0
  printf '    %s:\n' "$label"
  printf '      %s\n' "${@:1:10}"
  [ $# -le 10 ] || printf '      ... and %d more\n' $(( $# - 10 ))
  warn "$label: $# file(s), listed in the check output"
}

section_check() {
  log "check: RPATH, library resolution, SRTP and database support"
  need "$FSROOT/bin/freeswitch" "nothing installed in $FSROOT: run the build section first"

  local f dyn rp runp path kind entry lib lddout found needs_ours good total=0 ok=0 none=0 rpaths=""
  local -a files=() parts=() bad_entry=() runpath_ok=() no_rpath=() wrong_lib=() unresolved=() under_root=()

  # Every ELF file in the build: programs, libfreeswitch, modules, private libraries.
  local -a dirs=()
  for f in "$FSROOT/bin" "$FSROOT/lib" "$FSROOT/mod" "$FSDEPS/lib"; do
    [ ! -d "$f" ] || dirs+=("$f")
  done
  while IFS= read -r -d '' f; do
    if readelf -h "$f" >/dev/null 2>&1; then files+=("$f"); fi
  done < <(find "${dirs[@]}" -maxdepth 1 -type f ! -name '*.a' ! -name '*.la' -print0)

  for f in "${files[@]}"; do
    dyn=$(readelf -d "$f" 2>/dev/null || true)
    grep -q '(NEEDED)' <<<"$dyn" || continue            # loads nothing: nothing to check
    total=$((total + 1))
    rp=$(sed -n 's/.*(RPATH).*\[\(.*\)\]$/\1/p' <<<"$dyn")
    runp=$(sed -n 's/.*(RUNPATH).*\[\(.*\)\]$/\1/p' <<<"$dyn")
    # The loader ignores RPATH when RUNPATH is present, so RUNPATH is the one to judge.
    # A RUNPATH inside this build is fine (mod_kazoo gets one): it is only searched
    # after LD_LIBRARY_PATH and only for the file's direct dependencies.
    if [ -n "$runp" ]; then path=$runp kind=RUNPATH; else path=$rp kind=RPATH; fi

    if [ -n "$path" ]; then
      # Every entry must be inside this build (deps/lib, and lib/ which libtool adds).
      [ "$kind" = RUNPATH ] || rpaths+="$rp"$'\n'
      good=1
      IFS=: read -ra parts <<<"$path"
      for entry in "${parts[@]}"; do
        case "$entry" in
          "$FSROOT"/*) ;;
          *) bad_entry+=("${f#$FSROOT/}: $entry  (full $kind $path)"); good=0 ;;
        esac
      done
      if [ "$good" = 1 ]; then
        if [ "$kind" = RUNPATH ]; then runpath_ok+=("${f#$FSROOT/}: $runp"); else ok=$((ok + 1)); fi
      fi
    else
      # No RPATH is fine only if nothing the file needs lives in this build.
      needs_ours=0
      for lib in $(sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' <<<"$dyn"); do
        if [ -e "$FSDEPS/lib/$lib" ] || [ -e "$FSROOT/lib/$lib" ]; then needs_ours=1; fi
      done
      if [ "$needs_ours" = 1 ]; then no_rpath+=("${f#$FSROOT/}"); else none=$((none + 1)); fi
    fi

    # Where its libraries actually load from. Only " => " lines are libraries;
    # ldd also prints each file's name as a header.
    lddout=$(ldd "$f" 2>/dev/null || true)
    found=$(grep 'not found' <<<"$lddout" | awk '{print $1}' | tr '\n' ' ' || true)
    [ -z "$found" ] || unresolved+=("${f#$FSROOT/}: $found")
    found=$(grep ' => ' <<<"$lddout" | grep -E 'lib(sofia-sip-ua|spandsp|ks2?|signalwire_client2?|srtp2)\.so' \
              | grep -vF "$FSDEPS/lib/" | awk '{print $1 " => " $3}' | tr '\n' ' ' || true)
    [ -z "$found" ] || wrong_lib+=("${f#$FSROOT/}: $found")
    found=$(grep ' => /root/' <<<"$lddout" | awk '{print $1 " => " $3}' | tr '\n' ' ' || true)
    [ -z "$found" ] || under_root+=("${f#$FSROOT/}: $found")
  done

  printf '    %d ELF files that load libraries: %d with an RPATH inside %s, %d with a RUNPATH inside it, %d that need none\n' \
         "$total" "$ok" "$FSROOT" "${#runpath_ok[@]}" "$none"
  if [ -n "$rpaths" ]; then
    echo "    RPATH values found (files, value):"
    sed '/^$/d' <<<"$rpaths" | sort | uniq -c | sort -rn | sed 's/^ */      /'
  fi
  if [ ${#runpath_ok[@]} -gt 0 ]; then
    echo "    RUNPATH inside the build (fine, for information):"
    printf '      %s\n' "${runpath_ok[@]}"
  fi

  report "RPATH/RUNPATH entry outside $FSROOT" "${bad_entry[@]}"
  report "no RPATH or RUNPATH, but needs a library from this build" "${no_rpath[@]}"
  report "sofia-sip / spandsp / libks / signalwire / libsrtp2 loaded from outside $FSDEPS/lib" "${wrong_lib[@]}"
  report "library loaded from under /root (the freeswitch user can't read it)" "${under_root[@]}"
  report "unresolved libraries" "${unresolved[@]}"

  if [ $(( ${#bad_entry[@]} + ${#no_rpath[@]} + ${#wrong_lib[@]} + ${#under_root[@]} + ${#unresolved[@]} )) -eq 0 ]; then
    echo "    OK: every RPATH/RUNPATH points inside $FSROOT, and sofia-sip, spandsp, libks,"
    echo "        signalwire and libsrtp2 load from $FSDEPS/lib for every file"
  fi
  [ ${#unresolved[@]} -eq 0 ] || die "unresolved libraries (listed above)"

  # SRTP: v1.11.5 loads a separate libsrtp2, which should be the OpenSSL build in
  # deps/, not Debian's NSS build. (v1.11.4 built libsrtp into libfreeswitch.)
  local fsldd srtp srtpldd
  fsldd=$(ldd "$FSROOT/lib/libfreeswitch.so" 2>/dev/null || true)
  srtp=$(awk '$1 ~ /^libsrtp2\.so/ {print $3}' <<<"$fsldd")
  if [ -z "$srtp" ]; then
    warn "libfreeswitch loads no libsrtp2: this isn't a v1.11.5 build (v1.11.4 built libsrtp in). Check FSVER and the source section."
  else
    srtpldd=$(ldd "$srtp" 2>/dev/null || true)
    if grep -q 'libnss3\.so' <<<"$srtpldd"; then
      warn "libfreeswitch loads $srtp, an NSS build of libsrtp2: SRTP slows down sharply with many concurrent legs. Rebuild with the deps section (OpenSSL)."
    elif grep -q 'libcrypto\.so' <<<"$srtpldd"; then
      echo "    SRTP: $srtp (OpenSSL)"
    else
      warn "$srtp links neither OpenSSL nor NSS (built without --enable-openssl): no AES-GCM, slower AES-CM"
    fi
  fi

  grep -q 'libodbc\.so' <<<"$fsldd" \
    && echo "    core ODBC: linked" \
    || warn "libfreeswitch.so isn't linked to libodbc: core ODBC support is missing"
  if [ -f "$FSROOT/mod/mod_pgsql.so" ]; then echo "    mod_pgsql: built"; else warn "mod_pgsql.so wasn't built"; fi
  if [ -x "$FSROOT/bin/epmd" ]; then echo "    epmd: in bin/"
  else warn "$FSROOT/bin/epmd missing: mod_kazoo can't start epmd itself (build section copies it)"; fi
}

# ---- 6. Kazoo's FreeSWITCH config --------------------------------------------
section_config() {
  log "config: Kazoo's FreeSWITCH config"
  need "$FSROOT/bin/freeswitch" "nothing installed in $FSROOT: run the build section first"
  local conf=$FSROOT/conf kconf left backup n
  if [ -f "$conf/autoload_configs/kazoo.conf.xml" ] && [ "$FORCE_CONFIG" != 1 ]; then
    echo "    $conf already holds a Kazoo config, leaving it (--force-config replaces it)"
    prune_loads "$conf/autoload_configs/modules.conf.xml" report
    return 0
  fi
  # Get the new config's source before moving anything, so a bad PREV_FSROOT or a
  # failed clone leaves conf/ as it was.
  if [ -n "$PREV_FSROOT" ]; then
    need "$PREV_FSROOT/conf/autoload_configs/kazoo.conf.xml" "$PREV_FSROOT/conf is not a Kazoo config"
  else
    clone_at "$KAZOO_CONFIGS_URL" "$KAZOO_CONFIGS_REF" "$FSSRC/kazoo-configs-freeswitch"
  fi
  # Never delete a config: move whatever is there aside first. After a first
  # make install that's FreeSWITCH's sample (vanilla) config; with --force-config
  # it's the Kazoo config being replaced. Two runs in one second get .1, .2, ...
  if [ -e "$conf" ]; then
    backup=$conf.bak-$(date +%Y%m%d-%H%M%S) n=
    while [ -e "$backup${n:+.$n}" ]; do n=$((${n:-0} + 1)); done
    backup=$backup${n:+.$n}
    mv -T "$conf" "$backup"
    if [ -f "$backup/autoload_configs/kazoo.conf.xml" ]; then
      echo "    old Kazoo config moved to $backup"
    else
      echo "    FreeSWITCH's sample config moved to $backup"
    fi
  fi

  if [ -n "$PREV_FSROOT" ]; then
    cp -a "$PREV_FSROOT/conf" "$conf"
    echo "    copied from $PREV_FSROOT/conf"
  else
    cp -r "$FSSRC/kazoo-configs-freeswitch/freeswitch" "$conf"

    # Hard-coded paths from 2600hz's packaged layout -> this build's directories.
    sed -i 's#/var/log/freeswitch/#$${log_dir}/#g' "$conf/autoload_configs/logfile.conf.xml"
    sed -i -e 's#/etc/kazoo/freeswitch/certs#$${certs_dir}#g' \
           -e 's#/etc/freeswitch/gateways/\*\.xml#$${conf_dir}/gateways/*.xml#g' \
           "$conf/sip_profiles/sipinterface_1.xml"
    sed -i 's#/etc/kazoo/images/no_video_avatar\.png#$${conf_dir}/images/no_video_avatar.png#g' \
           "$conf/autoload_configs/conference.conf.xml"
    mkdir -p "$conf/gateways" "$conf/images"
    # Placeholder avatar (1x1 PNG); replace with a real image if you use video conferences.
    base64 -d > "$conf/images/no_video_avatar.png" <<<'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='

    kconf=$conf/autoload_configs/kazoo.conf.xml
    sed -i -E "s#(name=\"cookie\"[[:space:]]+value=\")[^\"]*#\1$KAZOO_COOKIE#" "$kconf"
    sed -i -E "s#(name=\"shortname\"[[:space:]]+value=\")[^\"]*#\1$KAZOO_SHORTNAME#" "$kconf"
    grep -qE "name=\"cookie\"[[:space:]]+value=\"$KAZOO_COOKIE\"" "$kconf" \
      || warn "couldn't set cookie in $kconf; set it by hand"
    grep -qE "name=\"shortname\"[[:space:]]+value=\"$KAZOO_SHORTNAME\"" "$kconf" \
      || warn "couldn't set shortname in $kconf; set it by hand"
  fi

  # Kazoo's config loads some modules this build leaves out (mod_ilbc, mod_siren).
  prune_loads "$conf/autoload_configs/modules.conf.xml" remove

  left=$(grep -rnE '/etc/kazoo|/etc/freeswitch|/var/log/freeswitch' "$conf" --include='*.xml' || true)
  [ -z "$left" ] || warn "packaged paths left in config:
$left"

  # A config copied in as root must stay writable by the service user.
  if id freeswitch >/dev/null 2>&1; then chown -R freeswitch:freeswitch "$conf"; fi
}

# ---- 7. Service user and systemd template unit --------------------------------
section_service() {
  log "service: freeswitch user and freeswitch@.service"
  id freeswitch >/dev/null 2>&1 || \
    useradd --system --user-group --home-dir /nonexistent --no-create-home \
            --shell /usr/sbin/nologin freeswitch
  # Binaries stay root-owned; FreeSWITCH writes only to these.
  local d
  for d in conf db log run recordings storage cache certs; do
    mkdir -p "$FSROOT/$d"
    chown -R freeswitch:freeswitch "$FSROOT/$d"
  done

  cat > /etc/systemd/system/freeswitch@.service <<'EOF'
# One FreeSWITCH build per instance: freeswitch@1.11.5 runs /usr/local/freeswitch-1.11.5.
# Enable only one instance at a time: they share ports and the Erlang node name.
[Unit]
Description=FreeSWITCH %i
Wants=network-online.target
After=network-online.target

[Service]
Type=forking
# bin/ first: mod_kazoo runs "epmd -daemon" from PATH if no epmd is running.
Environment=PATH=/usr/local/freeswitch-%i/bin:/usr/local/bin:/usr/bin:/bin
PIDFile=/usr/local/freeswitch-%i/run/freeswitch.pid
ExecStart=/usr/local/freeswitch-%i/bin/freeswitch -u freeswitch -g freeswitch -ncwait -nonat
TimeoutStartSec=60
Restart=on-failure
LimitCORE=infinity
LimitNOFILE=100000
LimitNPROC=60000
LimitSTACK=250000
LimitRTPRIO=infinity
LimitRTTIME=infinity

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

# ---- Summary -----------------------------------------------------------------
summary() {
  log "Done: FreeSWITCH $FSVER in $FSROOT (sections: ${RUN[*]})"
  local running
  running=$(systemctl list-units --plain --no-legend 'freeswitch@*' 2>/dev/null | awk '{print $1}' || true)
  if [ -x "$FSROOT/bin/freeswitch" ]; then
    cat <<EOF
    Console test:   $FSROOT/bin/freeswitch -nonat -c
    Switch to it:   ${running:+systemctl disable --now $running && }systemctl enable --now freeswitch@$FSV
    Then in kazoo:  scripts/sup ecallmgr_maintenance add_fs_node freeswitch@\$(hostname $( [ "$KAZOO_SHORTNAME" = true ] && echo -s || echo -f ))
EOF
  fi
  echo "    Manual work:    . $FSSRC.env"
  if [ ${#WARNINGS[@]} -gt 0 ]; then
    printf '\n%d warning(s):\n' "${#WARNINGS[@]}"
    printf '  - %s\n' "${WARNINGS[@]}"
  fi
}

# ---- Command line ------------------------------------------------------------
is_section() { local s; for s in "${SECTIONS[@]}"; do [ "$s" = "$1" ] && return 0; done; return 1; }

main() {
  local named=() from="" s n flag started
  while [ $# -gt 0 ]; do
    case $1 in
      --from)         [ $# -ge 2 ] || die "--from needs a section"; from=$2; shift ;;
      --from=*)       from=${1#--from=} ;;
      --no-packages)  INSTALL_APT=0 ;;
      --no-sounds)    INSTALL_SOUNDS=0 ;;
      --no-config)    INSTALL_CONFIG=0 ;;
      --no-service)   INSTALL_SERVICE=0 ;;
      --force-deps)   FORCE_DEPS=1 ;;
      --force-config) FORCE_CONFIG=1 ;;
      --list)         printf '%s\n' "${SECTIONS[@]}"; exit 0 ;;
      -h|--help)      usage; exit 0 ;;
      -*)             die "unknown option: $1 (see --help)" ;;
      *)              is_section "$1" || die "unknown section: $1 (sections: ${SECTIONS[*]})"
                      named+=("$1") ;;
    esac
    shift
  done
  [ -z "$from" ] || is_section "$from" || die "unknown section: $from (sections: ${SECTIONS[*]})"
  [ -z "$from" ] || [ ${#named[@]} -eq 0 ] || die "use either --from or section names, not both"

  # Which sections run, always in the order of SECTIONS.
  RUN=()
  if [ ${#named[@]} -gt 0 ]; then
    for s in "${SECTIONS[@]}"; do
      for n in "${named[@]}"; do
        if [ "$s" = "$n" ]; then RUN+=("$s"); break; fi
      done
    done
  else
    if [ -z "$from" ]; then started=1; else started=0; fi
    for s in "${SECTIONS[@]}"; do
      [ "$s" != "$from" ] || started=1
      [ "$started" = 1 ] || continue
      flag=${SKIP_FLAG[$s]:-}
      if [ -n "$flag" ] && [ "${!flag}" != 1 ]; then continue; fi
      RUN+=("$s")
    done
  fi
  [ ${#RUN[@]} -gt 0 ] || die "nothing to run"

  prepare
  for s in "${RUN[@]}"; do
    "section_$s"
  done
  summary
}

main "$@"