#### Building FreeSWITCH v1.11.5 from source for Kazoo 4.4 (Debian 13)

```
project_id: 5a3e63e4-08e9-49f2-85df-f35252825779
thread_id: 5f6acf3c-a55f-4227-b48b-9da695e058b8
```

**This is the v1.11.5 guide, with its own build script, `build-freeswitch-1.11.5.sh`.**
For v1.11.4, use `claude/freeswitch-1.11.4-for-kazoo-debian13.md` and its
`build-freeswitch-1.11.4.sh`. A later FreeSWITCH release gets a guide of its own
once its library requirements have been checked.

A from-source build of FreeSWITCH **v1.11.5** with **mod_kazoo**, for use with an
OpenKazoo 4.4 dev node on Debian 13 (trixie). For uses beyond Kazoo it also
builds **mod_verto**, **mod_lua**, **PostgreSQL** (`mod_pgsql`) and **ODBC**
(in the core). No SignalWire token is needed.

Each build lives in its own versioned folder, `/usr/local/freeswitch-<version>`,
with its own private libraries. A systemd template unit, `freeswitch@.service`,
runs whichever version you name, so switching versions is two `systemctl`
commands. There is no `/usr/local/freeswitch` symlink.

The steps below explain each part. [The build script](#build-script) at the end
does steps 1–7 in one go.

#### Background

- **Kazoo needs mod_kazoo.** ecallmgr talks to FreeSWITCH over Erlang
  distribution by calling `{mod_kazoo, Node}`. Stock FreeSWITCH will not work.
- **mod_kazoo comes from OpenKazoo's repository,**
  `https://github.com/openkazoo/freeswitch-mod_kazoo`, branch `4.4`, not
  `freeswitch/mod_kazoo`. It lives outside the FreeSWITCH tree, is built by
  pointing one line of FreeSWITCH's `modules.conf` at its checkout, and links
  against the `ei` library from your Erlang install.
- **Use FreeSWITCH 1.11.x on Debian 13.** The 1.10 branch requires the old
  `libpcre`, which trixie no longer ships. 1.11 uses `libpcre2`.
- **Pin the v1.11.5 tag, not `master`.** Master moves on after every release
  and can raise library requirements at any time. Every library in step 2 is
  pinned to a tag too, mod_kazoo to a commit, and the build script checks each
  tag's commit.
- **What changed from v1.11.4 to v1.11.5** (released 8 December 2026, a
  security and stability release):
  - **libsrtp is no longer bundled.** FreeSWITCH now needs a separate
    `libsrtp2 >= 2.1.0`. Step 2 builds it into `deps/` with OpenSSL, as the
    bundled copy was. Debian's `libsrtp2-dev` is built with NSS, which gets far
    slower per packet as concurrent SRTP legs grow, so don't install it.
  - **sofia-sip must be at least 1.13.20** (was 1.13.18), and **libks at least
    2.0.11** (was 2.0.0).
  - `modules.conf` has no added or removed modules, and the new core function
    (`switch_channel_expand_variables_callback`) leaves existing callers, such
    as mod_kazoo, unchanged.
- **mod_kazoo on 1.11 is not proven at runtime.** The upstream
  `freeswitch/mod_kazoo` code (unchanged since February 2024, before 1.11
  existed) passes a strict syntax and type check against the v1.11.4 headers
  and compiles and links in a real build; it hasn't been rechecked against
  v1.11.5. The OpenKazoo copy hasn't been checked that way yet: build it, run
  the [step 5 checks](#check-the-build), and test calls before relying on it.

#### Layout

```
/usr/src/fs-1.11.5/
  libs/                         libks, sofia-sip, spandsp, signalwire-c, libsrtp, libbacktrace sources
  freeswitch/                   FreeSWITCH source
  mod_kazoo/                    mod_kazoo source, at a pinned commit
  kazoo-configs-freeswitch/     2600hz's FreeSWITCH config for Kazoo
/usr/src/fs-1.11.5.env          the variables below, for later manual work
/usr/local/freeswitch-1.11.5/   the build: bin/ conf/ lib/ mod/ log/ sounds/ ...
  deps/                         its private copies of the five libraries
/etc/systemd/system/freeswitch@.service   one unit for every version
```

- **Every build is self-contained.** Its binaries and modules carry the path to
  their own `deps/lib` (an `RPATH`, see [Assumptions](#assumptions)), so two
  builds never load each other's sofia-sip or spandsp. Nothing goes in
  `/etc/ld.so.conf.d`.
- **Every build uses its own folder's paths.** With
  `--prefix=/usr/local/freeswitch-1.11.5 --disable-fhs`, the binary always uses
  that folder's `conf/`, `mod/`, `db/` and `log/`. Building or installing a new
  version can't touch the running one, and you can check a new build fully
  before switching to it.
- **Source trees are per version too,** because `modules.conf` and the configure
  results are per build.

#### Assumptions

- Building as **root**. If you use a regular user with `sudo`, see the note in
  [step 5](#5-build-and-install).
- **Erlang/OTP 27 installed with kerl**, e.g. at `/root/erlang/27.3.4.20`. Use
  the same Erlang your Kazoo node runs on.

Set these in **every shell** you build in, with the version you're building.
Every later step relies on them. (The build script writes them to
`/usr/src/fs-<version>.env`; `. /usr/src/fs-1.11.5.env` restores them later.)

```sh
export KERL_OTP=/root/erlang/27.3.4.20        # your kerl install
. $KERL_OTP/activate                          # erl, escript, epmd on PATH

export FSVER=v1.11.5                          # FreeSWITCH tag to build
export FSROOT=/usr/local/freeswitch-${FSVER#v}    # the build's install folder
export FSDEPS=$FSROOT/deps                    # its private libraries
export FSSRC=/usr/src/fs-${FSVER#v}           # its source trees

export PKG_CONFIG_PATH=$FSDEPS/lib/pkgconfig
export CMAKE_PREFIX_PATH=$FSDEPS
export FS_LDFLAGS="-Wl,-rpath,$FSDEPS/lib -Wl,--disable-new-dtags"
```

**What `FS_LDFLAGS` does:** `-Wl,` passes the rest to the linker. `-rpath`
stores `$FSDEPS/lib` inside each binary and library, and the loader searches it
first. `--disable-new-dtags` stores it as `RPATH` rather than Debian's default
`RUNPATH`: `RPATH` also covers libraries loaded *by* other libraries (modules
loaded into `libfreeswitch`, signalwire-c loading libks), while `RUNPATH` only
covers a file's direct dependencies. `RPATH` is formally deprecated but fully
supported by glibc; the trade-off is that `LD_LIBRARY_PATH` can't override it.
The path is fixed at build time: rename the folder and you must rebuild.

**Pitfall: a new shell loses all of this.** Configure then finds no sofia-sip,
or worse, `FSROOT` is empty and `--prefix=` installs somewhere unexpected. Source
the `.env` file first.

---

#### 1. Debian packages

```sh
apt install \
  build-essential cmake automake autoconf libtool-bin pkg-config git wget \
  libssl-dev zlib1g-dev libdb-dev libncurses-dev libexpat1-dev libgdbm-dev bison \
  libtpl-dev libtiff-dev uuid-dev libpcre2-dev libedit-dev libsqlite3-dev \
  libcurl4-openssl-dev nasm libogg-dev libspeex-dev libspeexdsp-dev libldns-dev \
  libopus-dev libsndfile1-dev libflac-dev libvorbis-dev \
  libshout3-dev libmpg123-dev libmp3lame-dev \
  libminiupnpc-dev libnatpmp-dev libjpeg-dev libpng-dev libpq-dev flite1-dev liblua5.3-dev unixodbc-dev \
  libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev
```

What some of these are for:

| Package(s) | Needed by | Notes |
|---|---|---|
| `wget` | `make sounds-install` | Downloads the sound files. `libcurl4-openssl-dev` does not install a `curl` or `wget` command, and a minimal Debian has neither. |
| `libssl-dev` | Core, sofia-sip, libsrtp (step 2) | libsrtp is built against OpenSSL here. |
| `libminiupnpc-dev`, `libnatpmp-dev` | FreeSWITCH core (1.11) | No longer bundled; configure stops without them. |
| `libjpeg-dev` | FreeSWITCH core | Required. |
| `libpng-dev` | Core image functions + `mod_png` | Without it, conference avatars/overlays don't work (see [mod_png](#mod_png-and-libpng)). |
| `libpq-dev` | `mod_pgsql` | PostgreSQL. Since 1.10 this is the only PostgreSQL support: it moved out of the core into `mod_pgsql`. |
| `unixodbc-dev` | FreeSWITCH core | ODBC support in the core (`--enable-core-odbc-support`, step 4). Database drivers are separate packages, e.g. `odbc-postgresql`, `odbc-mariadb`. |
| `flite1-dev` | `mod_flite` | Kazoo's config loads `mod_flite`. |
| `liblua5.3-dev` | `mod_lua` | Lua scripting. FreeSWITCH accepts LuaJIT or Lua 5.1–5.3, **not 5.4**, so don't swap in `liblua5.4-dev`. |
| `libav*`, `libsw*` | `mod_av` | H.264 transcoding and video files (see [mod_av](#mod_av)). |

`erlang-dev` is **not** needed: mod_kazoo uses the `ei` headers from your kerl
install. Debian packages are shared by all builds; only step 2 onward is per
version.

**Don't install `libsrtp2-dev`:** it's Debian's NSS build (see step 2). If
something else already installed it, no harm done: configure and the loader find
the copy in `deps/` first, and the step 5 checks report any file that loads the
system one.

#### 2. Libraries Debian doesn't provide (into the build's `deps/`)

libks, sofia-sip, spandsp, signalwire-c and libsrtp go into `$FSDEPS`
(`/usr/local/freeswitch-1.11.5/deps`). Each is pinned to a release tag, like
FreeSWITCH itself, and to that tag's commit, so the build is repeatable.

| Library | Pinned tag | Commit | v1.11.5 configure requires | Required? |
|---|---|---|---|---|
| sofia-sip | `v1.13.20` | `32d723dd1877` | `sofia-sip-ua >= 1.13.20` | Always (core uses it) |
| spandsp | `v3.1.2` | `8a1ca58291c9` | `spandsp >= 3.1.1` | Always (core uses it) |
| libsrtp | `v2.8.3` | `64e5ecf17f54` | `libsrtp2 >= 2.1.0` | Always (core SRTP); new in v1.11.5 |
| libks | `v2.1.0` | `e0d99b6cce16` | `libks2 >= 2.0.11` (fallback `libks >= 1.8.2`) | Only for `mod_verto` / `mod_signalwire` |
| signalwire-c | `v2.0.7` | `37b5c560478a` | `signalwire_client2 >= 2.0.0` (fallback `signalwire_client >= 1.0.0`) | Only for `mod_signalwire` |
| libbacktrace | (a commit) | `0b9b49cf4a2c` | (built by libks's own build, from our clone) | With libks, for crash backtraces |

The full commits are in the build script's `PINNED_COMMITS`, checked against the
repositories on 17 December 2026. The v1.11.4 build (see its own guide) used
sofia-sip `v1.13.19`, spandsp `v3.1.1`, libks `v2.0.11`, signalwire-c `v2.0.6`,
and FreeSWITCH's bundled libsrtp 2.4.0.

- **Why these tags.** Each is its library's newest release, all published
  before FreeSWITCH v1.11.5 (whose own Docker builds take each library's
  latest code). Since the v1.11.4 pins they bring only fixes:
  - **libsrtp v2.8.3:** bounds checks on the tag and MKI length before
    unprotecting RTP (2.8.2), and rejection of invalid cryptex combinations.
    2.8 adds cryptex through new functions, leaving existing ones unchanged.
  - **libks v2.1.0:** WebSocket read fixes, HEP packet limits, bundled cJSON
    1.7.19.
  - **signalwire-c v2.0.7:** a WebSocket handshake buffer size fix.
  - **spandsp v3.1.2:** byte-order helpers made independent of the host.
- **libks v2.0.11 is the minimum to use:** earlier releases have a path-traversal
  bug (CVE-2026-49846). v1.11.5's configure now requires it too.
- **libsrtp is built with OpenSSL (`--enable-openssl`),** as FreeSWITCH's
  bundled copy was up to v1.11.4. With NSS, which Debian 13's `libsrtp2`
  package uses, the cost per packet climbs steeply as more SRTP legs run at
  once: a report against v1.11.5 measured about 1.5 ms per packet at 120 legs
  on Debian's build against 10 µs with OpenSSL, and more jitter even on plain
  RTP legs ([signalwire/freeswitch#3357](https://github.com/signalwire/freeswitch/issues/3357)).
  OpenSSL also gives AES-GCM.
- **Only libsrtp's shared library is built** (`make shared_library`); its
  configure adds `-fPIC` itself. No `bootstrap.sh`: the repository ships its
  `configure`.
- **sofia-sip can be newer, not older.** v1.11.5 refuses anything below
  v1.13.20.
- **Confirm the tags exist before cloning** (tag names can change):
  `git ls-remote --tags https://github.com/signalwire/signalwire-c | tail`
  (same for the others). It also shows each tag's commit, which must match the
  table.
- **Confirm the floors against your FreeSWITCH checkout** once step 3 has cloned it
  (the build script prints these):
  `grep -n -A1 -E 'PKG_CHECK_MODULES\(\[(KS|SPANDSP|SOFIA_SIP|SIGNALWIRE_CLIENT|SRTP)\]' $FSSRC/freeswitch/configure.ac`

```sh
mkdir -p $FSDEPS $FSSRC/libs && cd $FSSRC/libs
git -c advice.detachedHead=false clone -b v2.1.0  https://github.com/signalwire/libks
git -c advice.detachedHead=false clone -b v1.13.20 https://github.com/freeswitch/sofia-sip
git -c advice.detachedHead=false clone -b v3.1.2  https://github.com/freeswitch/spandsp
git -c advice.detachedHead=false clone -b v2.0.7  https://github.com/signalwire/signalwire-c
git -c advice.detachedHead=false clone -b v2.8.3  https://github.com/cisco/libsrtp

# Each must print the commit in the table above
for d in libks sofia-sip spandsp signalwire-c libsrtp; do echo "$d $(git -C $d rev-parse HEAD)"; done

git clone https://github.com/ianlancetaylor/libbacktrace
git -C libbacktrace -c advice.detachedHead=false checkout 0b9b49cf4a2c9229fc052d6716e1528b2f23e91a

# Make libks build libbacktrace from that clone, at that commit (see below)
sed -i "s#GIT_REPOSITORY https://github.com/ianlancetaylor/libbacktrace.*#GIT_REPOSITORY $FSSRC/libs/libbacktrace\n       GIT_TAG 0b9b49cf4a2c9229fc052d6716e1528b2f23e91a#" \
  libks/cmake/AddLibBacktrace.cmake

CMAKE_RPATH="-DCMAKE_INSTALL_RPATH=$FSDEPS/lib -DCMAKE_SHARED_LINKER_FLAGS=-Wl,--disable-new-dtags"

(cd libks && cmake . -DCMAKE_INSTALL_PREFIX=$FSDEPS -DCMAKE_INSTALL_LIBDIR=lib -DWITH_LIBBACKTRACE=1 $CMAKE_RPATH && make -j$(nproc) && make install)
(cd sofia-sip && ./bootstrap.sh && ./configure --with-pic --with-glib=no --without-doxygen --disable-stun --prefix=$FSDEPS LDFLAGS="$FS_LDFLAGS" && make -j$(nproc) && make install)
(cd spandsp && ./bootstrap.sh && ./configure --with-pic --prefix=$FSDEPS LDFLAGS="$FS_LDFLAGS" && make -j$(nproc) && make install)
(cd signalwire-c && cmake . -DCMAKE_INSTALL_PREFIX=$FSDEPS -DCMAKE_INSTALL_LIBDIR=lib $CMAKE_RPATH && make -j$(nproc) && make install)
(cd libsrtp && ./configure --prefix=$FSDEPS --enable-openssl LDFLAGS="$FS_LDFLAGS" && make -j$(nproc) shared_library && make install)

ls $FSDEPS/lib/pkgconfig      # expect libks2.pc, sofia-sip-ua.pc, spandsp.pc, signalwire_client2.pc, libsrtp2.pc
ldd $FSDEPS/lib/libsrtp2.so.1 | grep -E 'libcrypto|libnss3'   # expect libcrypto only (OpenSSL)
```

- **libbacktrace is cloned here, not by libks.** With `-DWITH_LIBBACKTRACE=1`,
  libks's `cmake/AddLibBacktrace.cmake` would clone
  `https://github.com/ianlancetaylor/libbacktrace` in the middle of the build,
  with no tag, so it would take whatever `master` holds then. It has no option to
  use a libbacktrace that's already built. The `sed` points it at our clone in
  `libs/libbacktrace` and pins commit `0b9b49cf` (3 Sep 2026), the one the first
  build of this guide used. libks still copies the clone into its own
  `external/` folder and compiles it, but locally, with no network access.
- **libbacktrace costs nothing at run time.** It's compiled into `libks2.so`
  (nothing extra in `deps/lib`) and only runs when libks prints a crash
  backtrace.
- **Pitfall: libks keeps its old copy.** Its `external/LibBacktrace` folder isn't
  refreshed when the pin changes. Delete it before rebuilding libks
  (`rm -rf libks/external/LibBacktrace`); the build script does this. Check what
  was built: `git -C libks/external/LibBacktrace/src/Project_LibBacktrace log -1 --format='%H %cd'`.
- `-DCMAKE_INSTALL_LIBDIR=lib` keeps both CMake builds out of
  `lib/x86_64-linux-gnu`, so one `PKG_CONFIG_PATH` finds everything.
- Only signalwire-c strictly needs the rpath (it links libks); the others get
  the same flags for consistency.
- `--disable-stun` turns off sofia-sip's own STUN client, which FreeSWITCH never
  uses. FreeSWITCH's `stun:`/`autonat:` settings in SIP profiles use its own
  core code and are unaffected.
- **CMake 4 pitfall:** Debian 13 ships CMake 3.31, which only warns about old
  `cmake_minimum_required` lines. CMake 4 (e.g. from backports or pip) refuses
  them; add `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` to both CMake lines. The build
  script does this automatically.

To upgrade one library later, build a new version folder rather than changing
`deps/` under a running build.

#### 3. FreeSWITCH source and modules.conf

```sh
cd $FSSRC
git -c advice.detachedHead=false clone -b $FSVER https://github.com/signalwire/freeswitch
git -C freeswitch rev-parse HEAD       # v1.11.5: 4bd5e8085484b876ef69813d75bc73bbebf660cb
git clone -b 4.4 https://github.com/openkazoo/freeswitch-mod_kazoo mod_kazoo
git -C mod_kazoo -c advice.detachedHead=false checkout 366c446941cf63f76f965607baa5c78d2d673e56

cd freeswitch
./bootstrap.sh -j                      # creates modules.conf (only if missing)

sed -i '/mod_kazoo/d' modules.conf     # no duplicate lines on a re-run
echo "$FSSRC/mod_kazoo" >> modules.conf
```

- **An absolute path in `modules.conf` builds the module in place** from that
  folder. Cloning mod_kazoo yourself, instead of the
  `mod_kazoo|<url> -b <branch>` form, lets you pin any branch, tag or
  **commit**, and the build never re-clones it.
- **Pitfall: clone it into a folder named `mod_kazoo`.** The repository is
  called `freeswitch-mod_kazoo`, and a plain `git clone` would use that name.
  FreeSWITCH takes the module's name from the folder, so `make mod_kazoo` and
  `mod_kazoo.so` depend on it.
- **Use the `4.4` branch,** which matches OpenKazoo 4.4. Not the repository's
  default branch.
- **mod_kazoo is pinned to commit `366c446941cf`** (23 May 2026, "Improve fetch
  handler timeout logging"), the head of the `4.4` branch on 17 December 2026.
  It's the same commit the v1.11.4 guide pins and its build was made and tested
  with. The branch itself would follow whatever it holds when you build. To
  test newer mod_kazoo code, run the script with `MOD_KAZOO_REF=4.4` (or
  another commit), and pin the commit you then test.
- **The build script notes when `4.4` moves past the pin.** Every run of the
  `source` section compares the pinned commit with OpenKazoo's `4.4` branch
  (`MOD_KAZOO_BRANCH`). If the branch has newer commits, it lists them and adds
  a warning to the end-of-run summary; the build still uses the pin. It also
  warns if the pin is no longer on the branch at all (the branch was rewritten).
  To check by hand without building:
  `git -C $FSSRC/mod_kazoo fetch -q origin && git -C $FSSRC/mod_kazoo log --oneline 366c446941cf..origin/4.4`
  (prints nothing while the branch hasn't moved).

Edit `modules.conf` so the modules **Kazoo's FreeSWITCH config loads** are
enabled (uncomment any that are commented out):

`mod_av`, `mod_conference`, `mod_expr`, `mod_http_cache`, `mod_spandsp`,
`mod_g723_1`, `mod_amr`, `mod_opus`, `mod_sndfile`,
`mod_local_stream`, `mod_tone_stream`, `mod_shout`, `mod_flite`, `mod_say_en`,
`mod_loopback`, `mod_event_socket`, `mod_sofia`

```sh
for m in mod_av mod_conference mod_expr mod_http_cache mod_spandsp \
         mod_g723_1 mod_amr mod_opus mod_sndfile mod_local_stream \
         mod_tone_stream mod_shout mod_flite mod_say_en mod_loopback \
         mod_event_socket mod_sofia; do
  sed -i -E "s@^#+[[:space:]]*([a-z0-9_]+/$m)[[:space:]]*\$@\1@" modules.conf
  grep -qE "^[a-z0-9_]+/$m\$" modules.conf || echo "not in modules.conf: $m"
done
```

Any module reported as "not in modules.conf" isn't in this FreeSWITCH version's
module list; Kazoo's config will log a load failure for it.

**Keep `mod_ilbc` and `mod_siren` switched off,** even though Kazoo's config
loads both. Each needs an external library FreeSWITCH no longer bundles, and
neither codec is needed here:

| Module | Codec | Library it needs |
|---|---|---|
| `mod_ilbc` | iLBC | `libilbc` |
| `mod_siren` | Polycom G.722.1 / G.722.1C (Siren 7 / Siren 14) | `libg7221` |

`mod_siren` is **not** G.722: ordinary wideband G.722 comes from `mod_spandsp`,
which stays on. This makes sure both are off, whatever the default
`modules.conf` or an earlier edit left:

```sh
sed -i -E 's@^(codecs/mod_(ilbc|siren))[[:space:]]*$@#\1@' modules.conf
```

Left on without their libraries, the build stops with
`You must install libilbc-dev to build mod_ilbc` or
`You must install libg7221-dev to build mod_siren`. Step 6 removes their load
lines from Kazoo's config.

Also make sure these are enabled, for uses beyond Kazoo. This turns them on if
they, or an earlier edit, commented them out:

```sh
for m in mod_lua mod_verto mod_pgsql; do
  sed -i -E "s@^#+[[:space:]]*([a-z0-9_]+/$m)[[:space:]]*\$@\1@" modules.conf
  grep -qE "^[a-z0-9_]+/$m\$" modules.conf || echo "not in modules.conf: $m"
done
```

- **`mod_lua`** builds against `liblua5.3-dev` from step 1.
- **`mod_verto`** is FreeSWITCH's own WebRTC protocol (JSON over secure
  WebSockets). It needs libks from step 2. It is separate from SIP over
  WebSockets, which `mod_sofia` handles.
- **`mod_pgsql`** is FreeSWITCH's PostgreSQL support, built against `libpq-dev`.
  ODBC is not a module: it's built into the core in step 4.

Kazoo's config loads none of them. See [Using the extra modules](#using-the-extra-modules)
to turn them on.

FreeSWITCH reads `modules.conf` every time `make` runs, so later edits to it
don't need a re-run of configure.

#### 4. Configure

In the same shell (kerl activated, the variables from
[Assumptions](#assumptions) set):

```sh
./configure --prefix=$FSROOT --disable-fhs --enable-core-odbc-support \
  --with-erlang=$(command -v erl) \
  LDFLAGS="$FS_LDFLAGS"
```

- **`--enable-core-odbc-support`** builds ODBC into the core. Configure would
  detect unixODBC on its own, but without the flag a missing `unixodbc-dev`
  just leaves ODBC out silently; with it, configure stops.

- **Watch the output for the Erlang check succeeding.** If it doesn't find
  Erlang, mod_kazoo is silently skipped.
- **`--disable-fhs` is required with `--prefix`.** Any `--prefix` switches
  FreeSWITCH to the FHS layout (config in `<prefix>/etc/freeswitch`, modules in
  `<prefix>/lib/freeswitch/mod`, logs under `<prefix>/var/...`).
  `--disable-fhs` keeps the self-contained layout (`bin/`, `conf/`, `mod/`,
  `log/`, `sounds/`, ...) under `$FSROOT`.
- **Pass `LDFLAGS` as a configure argument,** not just in the environment:
  configure records it and every module's Makefile uses it.
- **Re-run configure after installing new `-dev` packages.** Library detection
  happens here, not at `make` time.

#### 5. Build and install

```sh
make -j$(nproc)
make install
```

Then copy Erlang's `epmd` into the build's `bin/`:

```sh
install -m 755 "$(readlink -f "$(command -v epmd)")" $FSROOT/bin/epmd
```

- **Why:** mod_kazoo registers its node with epmd, Erlang's port mapper on
  port 4369. If none is running, it runs `epmd -daemon` itself, found through
  `PATH`. On a Kazoo dev node, Kazoo's VM already runs one. On a host with only
  FreeSWITCH, systemd's `PATH` doesn't include kerl, so that fallback fails
  unless `epmd` is in `bin/`, which the [unit](#7-service-user-and-systemd-template-unit)
  puts on `PATH`.
- **It must be named `epmd`,** not `fs_epmd`: mod_kazoo calls it by that name.
  (Upstream mod_kazoo's install step copied it as `fs_epmd`; OpenKazoo's doesn't
  copy it at all.)
- **It's safe to copy.** epmd is standalone: it links only against libc and
  needs nothing else from the Erlang install (`ldd $FSROOT/bin/epmd` to check).
  `readlink -f` copies the real file, since kerl's `bin/epmd` is a symlink. Its
  protocol is the same across OTP versions.
- **As a regular user** with `sudo`, use `sudo env "PATH=$PATH" ...` for
  `make install` and this copy: `sudo` replaces `PATH` with Debian's
  `secure_path`, dropping kerl.

#### Sounds and hold music

`make install` installs no audio. Kazoo's config points at the English
"callie" prompts and the 8 kHz hold music:

```sh
make sounds-install moh-install       # downloads from files.freeswitch.org (needs wget)
```

Other languages: e.g. `make sounds-fr-install`. 16 kHz versions:
`make hd-sounds-install`.

Sounds don't change between FreeSWITCH versions. For a second build, copy them
from the first instead: `cp -a /usr/local/freeswitch-1.11.4/sounds/. $FSROOT/sounds/`.
(To share one sounds folder across builds, see
[Sharing data between versions](#sharing-data-between-versions).)

#### Check the build

```sh
ls -l $FSROOT/mod/mod_kazoo.so $FSROOT/bin/epmd
```

If `mod_kazoo.so` is missing, configure didn't find Erlang. Re-run configure,
check its output for `erlang`, then:

```sh
make mod_kazoo && make mod_kazoo-install
```

Check each file uses **this build's** libraries:

```sh
readelf -d $FSROOT/lib/libfreeswitch.so $FSROOT/mod/mod_sofia.so $FSDEPS/lib/libsignalwire_client*.so \
  | grep -E 'File:|RPATH|RUNPATH'
ldd $FSROOT/lib/libfreeswitch.so $FSROOT/mod/mod_sofia.so $FSROOT/mod/mod_spandsp.so \
  | grep ' => ' | grep -E 'sofia-sip|spandsp|libks|signalwire|srtp'
ldd $FSROOT/bin/freeswitch $FSROOT/mod/*.so | grep 'not found'
ldd $FSROOT/mod/mod_kazoo.so | grep /root/
```

And the database support:

```sh
ldd $FSROOT/lib/libfreeswitch.so | grep libodbc     # core ODBC: should print a line
ldd $FSROOT/mod/mod_pgsql.so | grep libpq           # mod_pgsql: should print a line
```

And SRTP:

```sh
ldd $FSROOT/lib/libfreeswitch.so | grep libsrtp2               # should be under $FSDEPS/lib
ldd $FSDEPS/lib/libsrtp2.so.1 | grep -E 'libcrypto|libnss3'    # libcrypto = OpenSSL; libnss3 = NSS build
```

- Each `readelf` entry should say **`RPATH`** (not `RUNPATH`) and include
  `$FSDEPS/lib`. `RUNPATH` means the `--disable-new-dtags` flag didn't reach the
  linker.
- **Exception: `mod_kazoo.so` gets a `RUNPATH` of just `$FSROOT/lib`.** It's
  built from its own folder and doesn't pick up `FS_LDFLAGS`, so the linker's
  default applies. That's fine: apart from libc it needs only
  `libfreeswitch.so.1` (Erlang's `ei` is compiled in), which `freeswitch` has
  already loaded through its own `RPATH` before it opens any module, and
  `libfreeswitch.so` loads sofia-sip, libks and the rest from `deps/lib` through
  *its* `RPATH`.
- Every `ldd` path in the second command should be under `$FSDEPS/lib`.
- The last two commands should print nothing. **Pitfall:** kerl lives in
  `/root`, which the `freeswitch` service user can't read. mod_kazoo normally
  links Erlang's `ei` statically, so nothing under `/root` is needed at run
  time; if the last command prints anything, it is.

**The build script's `check` section does this for every file,** not just
these: every program and library in `bin/` and `lib/`, every module in `mod/`
and every library in `deps/lib`. For each file that loads libraries it checks
that:

- every `RPATH` or `RUNPATH` entry is inside this build. An entry elsewhere,
  even one listed alongside `deps/lib`, is reported, because the loader searches
  entries in order and could pick up another build's library first. (When a file
  has both, the loader ignores `RPATH`, so the check judges the `RUNPATH`.) A
  `RUNPATH` inside the build, like mod_kazoo's, is listed for information only;
- a file with neither doesn't need any library from this build;
- sofia-sip, spandsp, libks, signalwire and libsrtp2 actually resolve (by
  `ldd`) to `deps/lib`, and nothing resolves to `/root` or is missing;
- the libsrtp2 that libfreeswitch loads is built with OpenSSL (an NSS build, or
  one with no crypto library, is reported). If libfreeswitch loads no libsrtp2
  at all, the checkout isn't v1.11.5 (v1.11.4 built libsrtp in), and the check
  warns.

It prints a count of files checked and each distinct `RPATH` value with how
many files use it, then either one `OK` line or a list of offending files per
problem. A healthy build looks like:

```
    65 ELF files that load libraries: 63 with an RPATH inside /usr/local/freeswitch-1.11.5, 1 with a RUNPATH inside it, 1 that need none
    RPATH values found (files, value):
      49 /usr/local/freeswitch-1.11.5/lib:/usr/local/freeswitch-1.11.5/deps/lib
      8 /usr/local/freeswitch-1.11.5/deps/lib
      6 /usr/local/freeswitch-1.11.5/deps/lib:/usr/local/freeswitch-1.11.5/lib
    RUNPATH inside the build (fine, for information):
      mod/mod_kazoo.so: /usr/local/freeswitch-1.11.5/lib
    OK: every RPATH/RUNPATH points inside /usr/local/freeswitch-1.11.5, and sofia-sip, spandsp, libks,
        signalwire and libsrtp2 load from /usr/local/freeswitch-1.11.5/deps/lib for every file
    SRTP: /usr/local/freeswitch-1.11.5/deps/lib/libsrtp2.so.1 (OpenSSL)
```

(The counts and exact `RPATH` values will vary: libtool decides the
order and whether `lib/` is included. Any value made only of paths inside the
build is fine.) Run it alone with `./build-freeswitch-1.11.5.sh check`.

#### 6. Kazoo's FreeSWITCH config

Stock config won't work with Kazoo. Use 2600hz's config repo, branch `4.3`
(OpenKazoo 4.4's lineage). Do this **after** `make install`, which puts the
sample ("vanilla") config into `conf/`:

```sh
git clone -b 4.3 https://github.com/2600hz/kazoo-configs-freeswitch $FSSRC/kazoo-configs-freeswitch
mv -T $FSROOT/conf $FSROOT/conf.bak-$(date +%Y%m%d-%H%M%S)   # keep FreeSWITCH's sample config
cp -r $FSSRC/kazoo-configs-freeswitch/freeswitch $FSROOT/conf
```

**Always back up `conf/`, never delete it.** The sample config is FreeSWITCH's
reference for every module's settings, and any `conf/` you replace later may
hold edits you'd want back. `mv -T` fails rather than nesting the folder if the
backup name already exists.

**Coming from a v1.11.4 build,** copy the config you already tuned instead:
`mv -T $FSROOT/conf $FSROOT/conf.bak-$(date +%Y%m%d-%H%M%S) && cp -a /usr/local/freeswitch-1.11.4/conf $FSROOT/conf`.
The `$${...}` variables below make it work in any version folder unchanged.

**The build script never deletes or overwrites a config.** Whatever `conf/`
holds is moved to `conf.bak-<date>` first (`.1`, `.2` and so on are added if two
runs land in the same second): FreeSWITCH's sample config on a first install,
or the Kazoo config being replaced. It clones Kazoo's config, or checks
`PREV_FSROOT`, before moving anything, so a failed clone or a wrong
`PREV_FSROOT` leaves `conf/` as it was. It leaves an existing Kazoo config
alone unless you pass `--force-config`, and `--no-config` skips this step.

**`make install` doesn't touch an existing `conf/` either.** It writes the
sample config only when `conf/` doesn't exist, so re-running step 5 (or the
script's `build` section) after installing Kazoo's config is safe. No module's
install step writes to `conf/`.

#### kazoo.conf.xml

In `conf/autoload_configs/kazoo.conf.xml`:

- **`cookie`**: must match the Kazoo node's cookie (`kazoo_dev_cookie` for the
  OpenKazoo dev setup: `config/config-dev.ini` and `config/vm.args.dev`).
- **`shortname`**: must match how the Kazoo node is named. The dev script uses
  long names when the hostname contains a dot, short names when it doesn't.
  Dotted hostname → `false`; plain hostname → `true`.

#### Hard-coded paths to fix

The 4.3 config was written for 2600hz's packaged layout:

| File (under `conf/`) | Hard-coded path | Change to |
|---|---|---|
| `autoload_configs/logfile.conf.xml` (2 lines) | `/var/log/freeswitch/kazoo-debug.log`, `kazoo-error.log` | `$${log_dir}/kazoo-debug.log`, `$${log_dir}/kazoo-error.log` |
| `sip_profiles/sipinterface_1.xml` line 99 | `/etc/kazoo/freeswitch/certs` | `$${certs_dir}` |
| `sip_profiles/sipinterface_1.xml` line 198 | `/etc/freeswitch/gateways/*.xml` | `$${conf_dir}/gateways/*.xml` (and create that directory) |
| `autoload_configs/conference.conf.xml` line 263 | `/etc/kazoo/images/no_video_avatar.png` | `$${conf_dir}/images/no_video_avatar.png` (any PNG: placeholder for video participants without a camera) |

```sh
cd $FSROOT/conf
sed -i 's#/var/log/freeswitch/#$${log_dir}/#g' autoload_configs/logfile.conf.xml
sed -i -e 's#/etc/kazoo/freeswitch/certs#$${certs_dir}#g' \
       -e 's#/etc/freeswitch/gateways/\*\.xml#$${conf_dir}/gateways/*.xml#g' sip_profiles/sipinterface_1.xml
sed -i 's#/etc/kazoo/images/no_video_avatar\.png#$${conf_dir}/images/no_video_avatar.png#g' autoload_configs/conference.conf.xml
mkdir -p gateways images              # then put a PNG at images/no_video_avatar.png
grep -rnE '/etc/kazoo|/etc/freeswitch|/var/log/freeswitch' --include='*.xml' .   # should print nothing
```

Keep the single quotes: in double quotes the shell turns `$$` into its process
ID. **Don't use absolute `$FSROOT` paths in config:** a copied config would
then keep pointing at the old version's folder. The `$${...}` variables resolve
to each build's own directories.

The log path matters most: if the directory doesn't exist, you lose
FreeSWITCH's log. `scripts/kazoo-sync.sh` also mentions `/etc/kazoo`, but
nothing loads it.

`mod_sofia` is intentionally absent from `modules.conf.xml`: ecallmgr loads it
once it's ready to take calls.

**Remove load lines for modules this build leaves out,** so FreeSWITCH doesn't
log a load failure at every start. Kazoo's config loads `mod_ilbc` and
`mod_siren`, which aren't built (step 3); the same applies to `mod_av` if you
skipped it. This lists every
loaded module that isn't in `mod/`:

```sh
for m in $(grep -oE '^[[:space:]]*<load module="mod_[a-z0-9_]+"' $FSROOT/conf/autoload_configs/modules.conf.xml \
           | grep -oE 'mod_[a-z0-9_]+'); do
  [ -f $FSROOT/mod/$m.so ] || echo "not built: $m"
done
```

Delete the `<load module="..."/>` line for each one. The build script's config
section does this when it installs a config; on a config it leaves alone, it
only warns.

#### 7. Service user and systemd template unit

```sh
id freeswitch || useradd --system --user-group --home-dir /nonexistent \
  --no-create-home --shell /usr/sbin/nologin freeswitch

for d in conf db log run recordings storage cache certs; do
  mkdir -p $FSROOT/$d && chown -R freeswitch:freeswitch $FSROOT/$d
done
```

- **Binaries stay owned by root;** the service user only owns the folders
  FreeSWITCH writes to. (`certs/` is included because FreeSWITCH creates its
  DTLS certificate there on first start.)
- **Pitfall: re-run the `chown` after every `make install` or config copy.**
  Files written as root in those folders, such as a copied `conf/`, would
  otherwise be unwritable by FreeSWITCH. The build script does this at the end.

`/etc/systemd/system/freeswitch@.service`:

```ini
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
```

```sh
systemctl daemon-reload
```

- **`%i` is the version** after the `@`: `freeswitch@1.11.5` runs
  `/usr/local/freeswitch-1.11.5/bin/freeswitch`.
- **`Environment=PATH` puts the build's `bin/` first,** so mod_kazoo finds the
  `epmd` copied in step 5 when it needs to start one.
- **FreeSWITCH starts as root and drops to `freeswitch`** (`-u`/`-g`), as
  upstream's own unit does, so it can raise its limits and real-time priority
  first. `-ncwait` returns only once FreeSWITCH is up, which suits
  `Type=forking`.
- **The unit is shared with the v1.11.4 guide's builds.** Both scripts write
  the same unit; only the example version in its comment differs.
- **Pitfall: two instances at once.** Nothing stops you enabling
  `freeswitch@1.11.4` and `freeswitch@1.11.5` together; the second fails to
  bind its SIP ports and clashes with the first's Erlang node name. Always
  disable one before enabling the other (below).
- **Replace FreeSWITCH's generic `freeswitch.service` if you used it before.**
  Disable it (`systemctl disable --now freeswitch`) so it doesn't start a
  second copy at boot.

#### 8. Start and connect to Kazoo

For a first run, use the console to watch it start:

```sh
$FSROOT/bin/freeswitch -nonat -c
```

At the FreeSWITCH console, `kazoo status` (or `erlang status`) should show
mod_kazoo listening. Run it as the service afterwards:

```sh
systemctl enable --now freeswitch@1.11.5
```

If 1.11.4 is already running as a service, switch instead: see
[Switching versions](#switching-versions).

Then, from the kazoo checkout, with the Kazoo dev node running:

```sh
scripts/sup ecallmgr_maintenance add_fs_node freeswitch@$(hostname -f)   # long names
scripts/sup ecallmgr_maintenance add_fs_node freeswitch@$(hostname -s)   # if shortname=true
```

**`fs_cli`:** any version's copy works, since it connects to the event socket:
`/usr/local/freeswitch-1.11.5/bin/fs_cli`. An alias saves typing.

---

#### Switching versions

Build the new version first. From 1.11.4 to 1.11.5, with this guide's script:

```sh
PREV_FSROOT=/usr/local/freeswitch-1.11.4 ./build-freeswitch-1.11.5.sh
```

`PREV_FSROOT` copies the running version's `conf/` and `sounds/`.

**From 1.11.4, nothing else needs doing by hand.** The new `deps/` gets libsrtp
and the newer library tags, `modules.conf` is unchanged, mod_kazoo is the same
commit, and the copied Kazoo config needs no edits. The running 1.11.4 keeps its
own libraries throughout.

**For a later release,** start a guide for that version: check its configure
floors and any new library (see step 2), and pin its tags and their commits
there.

The new build is complete and checkable before you switch: run the checks in
step 5 against it. Then switch, between calls:

```sh
systemctl disable --now freeswitch@1.11.4
systemctl enable  --now freeswitch@1.11.5
systemctl list-units 'freeswitch@*'          # which one is running
```

ecallmgr reconnects on its own once mod_kazoo is listening again.

**Rolling back** is the same two commands with the names swapped. The old
folder is untouched, config, databases and all.

What each version keeps **separately**: `conf/`, `db/` (registrations, core
database), `log/`, `recordings/`, `storage/`. The rest normally needs no
carrying over for Kazoo, which keeps its state in its own databases, not
FreeSWITCH's. **Pitfall:** config changes made to the running version after the
new one was built aren't in the new copy. Compare before switching:
`diff -r /usr/local/freeswitch-1.11.4/conf /usr/local/freeswitch-1.11.5/conf`.

#### Sharing data between versions

To share large or long-lived folders (sounds, recordings) across builds, point
each build at one common location at configure time. FreeSWITCH's configure has
`--with-<name>dir` options for its directories; list them with:

```sh
./configure --help | grep -E 'with-.*dir'
```

For example `--with-soundsdir=/usr/local/share/freeswitch/sounds`. Then run
`make sounds-install moh-install` once; later builds find the sounds already
there. Keep `conf/`, `mod/` and `db/` per version.

---

#### Rebuilding mod_kazoo

Restore the build's settings first, then build the module from its checkout:

```sh
. /usr/src/fs-1.11.5.env
cd $FSSRC/mod_kazoo && git fetch && git checkout <branch|tag|commit>
cd $FSSRC/freeswitch && make mod_kazoo && make mod_kazoo-install
```

**From a different repo or a fork:** change the remote, or clone it elsewhere
and point `modules.conf` at that folder instead:

```sh
git -C $FSSRC/mod_kazoo remote set-url origin https://github.com/OWNER/mod_kazoo.git
# or
sed -i "s#^.*mod_kazoo.*#/home/you/src/mod_kazoo#" $FSSRC/freeswitch/modules.conf
```

- **Keep kerl activated** (the `.env` file does this). `--with-erlang` from the
  top-level configure isn't passed to the module's own configure.
- **Loading a new build:** restart the service, or in `fs_cli` run
  `reload mod_kazoo`. That briefly drops the Kazoo connection (ecallmgr
  reconnects), so do it between calls.
- **Pitfall: rebuilding in place changes the running version's module.** Keep
  the old one to roll back:
  `cp $FSROOT/mod/mod_kazoo.so $FSROOT/mod/mod_kazoo.so.prev` before
  `make mod_kazoo-install`.

---

#### Using the extra modules

mod_lua, mod_verto and mod_pgsql are built and installed, but Kazoo's config
doesn't load them. Core ODBC is always available once built.

#### mod_lua and mod_verto

Add to `conf/autoload_configs/modules.conf.xml`:

```xml
<load module="mod_lua"/>
<load module="mod_verto"/>
```

**mod_verto also needs its own config,** which Kazoo's config doesn't include.
Start from FreeSWITCH's sample:

```sh
cp $FSSRC/freeswitch/conf/vanilla/autoload_configs/verto.conf.xml $FSROOT/conf/autoload_configs/
```

- **Set the profile's bind addresses and ports** in `verto.conf.xml` (the sample
  listens on 8081 for `ws://` and 8082 for `wss://`), and open them in the
  firewall.
- **Browsers require `wss://`,** so mod_verto needs a certificate:
  `$FSROOT/certs/wss.pem`, holding the certificate chain and private key in
  one file. A self-signed one works for testing only; browsers reject it
  until you accept it by hand.
- **The sample's `context` and user directory settings** assume FreeSWITCH's
  vanilla dialplan and directory. With Kazoo's config those don't exist, so set
  them to whatever your own dialplan and users need.

#### PostgreSQL (mod_pgsql)

**Load it from `pre_load_modules.conf.xml`, not `modules.conf.xml`.** Database
modules must be loaded before the core opens its databases. Create
`conf/autoload_configs/pre_load_modules.conf.xml` if Kazoo's config doesn't
have one:

```xml
<configuration name="pre_load_modules.conf" description="Modules">
  <modules>
    <load module="mod_pgsql"/>
  </modules>
</configuration>
```

Then point a DSN at it with the `pgsql://` prefix, for example the core
database in `conf/autoload_configs/switch.conf.xml`:

```xml
<param name="core-db-dsn" value="pgsql://hostaddr=127.0.0.1 dbname=freeswitch user=freeswitch password='secret'"/>
```

The same form works for module settings such as a SIP profile's `odbc-dsn`.

#### ODBC (core)

1. **Install a driver** for your database, e.g. `apt install odbc-postgresql`
   or `odbc-mariadb`.
2. **Define a DSN** in `/etc/odbc.ini` (drivers are listed in
   `/etc/odbcinst.ini`). Test it with `isql -v <dsn> <user> <password>`.
3. **Use it in FreeSWITCH** as `<dsn>:<user>:<password>`, e.g.
   `<param name="odbc-dsn" value="freeswitch:fsuser:secret"/>`.

If FreeSWITCH logs `ODBC IS NOT AVAILABLE!`, it was built without ODBC: check
the step 5 `ldd` line and the configure flag in step 4.

**Kazoo doesn't need either.** With Kazoo, FreeSWITCH keeps its own small
state in SQLite by default, and Kazoo keeps its data in its own databases.

---

#### Optional modules

#### mod_av

FreeSWITCH's bridge to FFmpeg. It provides:

- **H.264, H.263, H.263+ encode/decode.** Needed whenever FreeSWITCH must decode
  or re-encode H.264: transcoding, video conference mixing, overlays.
- **Video files and streams:** `mp4`, `mov`, `mkv`, `webm`, `rtmp`, `rtsp`.

Not needed for audio, VP8/VP9 (built into the core via bundled libvpx), or H.264
passthrough between two H.264 endpoints (`mod_h26x`). mod_av (since v1.11.4) supports
FFmpeg up to 8, so Debian 13's FFmpeg 7 is fine. If its libraries are missing,
the build stops with "You must install libavformat-dev and libswscale-dev to
build mod_av". Add it later without a full rebuild: `make mod_av-install`.

#### mod_png and libpng

`mod_png` plays a PNG as a still video stream (`playback /path/image.png`) and
adds `uuid_write_png` to snapshot a call's video frame. Kazoo doesn't load it.

`libpng-dev` matters anyway: without it the core compiles stub image functions
that log "This function is not available, libpng not installed". Video
conferences then show blank tiles for camera-less participants (the
`video-no-video-avatar` image) and lose logos/overlays.

---

#### Troubleshooting

#### Harmless build warnings

- **`Linking the shared library libfreeswitch.la against the static library libs/libvpx/libvpx.a is not portable!`**
  FreeSWITCH builds its bundled libvpx/libyuv with `-fPIC` and links them into
  `libfreeswitch.so`. Normal. The real problem would be an *error*:
  `relocation R_X86_64_32 ... recompile with -fPIC`. In that case run
  `make clean` and rebuild without extra `CFLAGS`.
- **`kazoo_ei.h:10:9: warning: "VERSION" redefined`** (mod_kazoo): the build
  passes its own `-DVERSION`; mod_kazoo redefines it. Harmless.
- **`Linking the shared library mod_kazoo.la against the non-libtool objects kazoo_definitions.o is not portable!`**
  That object is mod_kazoo's embedded default config. Harmless.

#### Finding the real error

With `make -j`, the failing module's error scrolls by, interleaved with others,
and the tail shows only `make[2]: *** ... Error 1`. Re-run without `-j`
(already-built modules are skipped):

```sh
make 2>&1 | tee build.log
grep -n -E "error:|\*\*\* \[|Error [0-9]" build.log | head -20
```

The first `error:` line and the path above it (`src/mod/<category>/mod_<name>`)
name the module. Then either install its `-dev` package (and re-run configure)
or comment it out of `modules.conf` and run `make` again. The build script keeps
a full log in `$FSSRC/build-<date>.log`.

#### Known configure/build stops

| Symptom | Fix |
|---|---|
| `Library requirements (miniupnpc >= 2.1) not met` | `apt install libminiupnpc-dev libnatpmp-dev` |
| `Library requirements (libsrtp2 >= 2.1.0) not met` | libsrtp isn't in `deps/`. Run step 2 (`./build-freeswitch-1.11.5.sh deps`), check `ls $FSDEPS/lib/pkgconfig/libsrtp2.pc` and `echo $PKG_CONFIG_PATH`. Don't `apt install libsrtp2-dev` (NSS build, see step 2) |
| `You must install libilbc-dev to build mod_ilbc` or `libg7221-dev to build mod_siren` | The module got switched on: comment out `codecs/mod_ilbc` / `codecs/mod_siren` in `modules.conf` (step 3), then build again |
| `mod_lua.cpp: fatal error: lua.h: No such file or directory` | `apt install liblua5.3-dev` + re-run configure (not 5.4: FreeSWITCH doesn't support it) |
| `mod_pgsql` fails on missing libpq | `apt install libpq-dev` + re-run configure |
| Configure stops on ODBC / `SQLDisconnect` | `apt install unixodbc-dev` + re-run configure |
| `mod_png` fails | `apt install libpng-dev` + re-run configure |
| `mod_av` fails | Install the `libav*`/`libsw*` packages above + re-run configure |
| Configure can't find sofia-sip / spandsp / libks | `echo $PKG_CONFIG_PATH`: a new shell loses the [Assumptions](#assumptions) exports. `. /usr/src/fs-<version>.env` |
| Configure finds them but `sofia-sip-ua >= 1.13.xx` fails | The pinned tag is older than this FreeSWITCH needs; see the table in step 2 |
| Build script: `... is pinned to ...: the tag was moved upstream` | A release tag now points at a different commit. Find out why (a re-release, or a compromised repository) before changing `PINNED_COMMITS` |
| Build script: `mod_kazoo: OpenKazoo's 4.4 branch has moved ...` | A warning, not a stop: the build still uses the pinned commit. Review the listed commits; to try them, set `MOD_KAZOO_REF` (step 3) |
| `Compatibility with CMake < 3.5 has been removed` | CMake 4: add `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` to the CMake lines in step 2 |
| `make sounds-install` fails to download | `apt install wget`, then re-run configure so it finds it |

#### Wrong libraries at run time

| Symptom | Cause / fix |
|---|---|
| `error while loading shared libraries: libsofia-sip-ua.so.0` | The binary has no path to `deps/lib`: `FS_LDFLAGS` wasn't set at configure. Re-run configure with it, `make clean && make && make install`. |
| `readelf` shows `RUNPATH`, not `RPATH` | Expected for `mod_kazoo.so` (see step 5). On any other file, `--disable-new-dtags` didn't reach the linker: check `grep LDFLAGS config.log`. |
| `ldd` points into another version's folder or `/usr/local/lib` | A file was built without the path. Check `/etc/ld.so.conf.d/` for a leftover `fsdeps.conf` and remove it (`ldconfig` after). |
| Check reports an NSS build of libsrtp2, or libsrtp2 from `/lib/x86_64-linux-gnu` | libfreeswitch was linked against Debian's libsrtp2: `deps/` had no `libsrtp2.pc` at configure time. Run the deps section, re-run configure, then `make && make install`. |
| `ODBC IS NOT AVAILABLE!` in the log | Built without core ODBC: install `unixodbc-dev`, re-run configure with `--enable-core-odbc-support`, rebuild. |
| A `pgsql://` DSN doesn't connect / isn't recognised | `mod_pgsql` isn't loaded, or is loaded from `modules.conf.xml`. Load it from `pre_load_modules.conf.xml`. |
| Service fails, log shows `Permission denied` under `$FSROOT` | Files written as root after the `chown` in step 7. Re-run that loop. |

---

#### An install from before this layout

An earlier install at `/usr/local/freeswitch` (a real folder, with its
libraries in `/usr/local/fsdeps` found via `/etc/ld.so.conf.d/fsdeps.conf`)
can stay where it is until the new build is running. Its paths are baked in as
`/usr/local/freeswitch`, so **don't rename it**: it would stop finding its
config and modules.

To run it through the template unit meanwhile, give it a versioned name with a
link (its own paths still go to the real folder):

```sh
ln -s freeswitch /usr/local/freeswitch-legacy
systemctl disable --now freeswitch          # its old unit, if any
systemctl enable  --now freeswitch@legacy
```

Its folders must be writable by the `freeswitch` user, as in step 7. Once you've
switched to a new build and are happy with it, remove the old install:

```sh
systemctl disable freeswitch@legacy
rm /usr/local/freeswitch-legacy
rm -rf /usr/local/freeswitch /usr/local/fsdeps /etc/ld.so.conf.d/fsdeps.conf && ldconfig
```

`fsdeps.conf` must go last: until then the old build needs it, and while it
exists, any file without an `RPATH` can pick up those libraries.

#### Removing a version

Make sure it isn't running (`systemctl list-units 'freeswitch@*'`), then, for
example for the v1.11.4 build once 1.11.5 has replaced it:

```sh
systemctl disable freeswitch@1.11.4
rm -rf /usr/local/freeswitch-1.11.4       # the build, its deps/, conf, db, logs
rm -rf /usr/src/fs-1.11.4 /usr/src/fs-1.11.4.env   # its sources
```

The build and its libraries live in one folder, so they can't be removed out
of step. To remove FreeSWITCH entirely, also remove
`/etc/systemd/system/freeswitch@.service` and run `systemctl daemon-reload`.

---

#### Build script

`build-freeswitch-1.11.5.sh` does steps 1–7 for v1.11.5 and checks the result. It
never starts, stops or switches a service; it prints the commands to switch.
Run it as root.

**Each step is a section** (a function in the script) that can be run on its
own:

| Section | Does | Guide step |
|---|---|---|
| `packages` | `apt install` the build dependencies | 1 |
| `deps` | clone and build the five libraries into `deps/` (plus libbacktrace, built into libks), checking each tag's commit | 2 |
| `source` | clone FreeSWITCH and mod_kazoo at their pins, warn if mod_kazoo's `4.4` branch has moved on, edit `modules.conf` | 3 |
| `configure` | run FreeSWITCH's configure | 4 |
| `build` | `make` and `make install`, check `mod_kazoo.so` | 5 |
| `sounds` | download sounds and hold music, or copy them from `PREV_FSROOT` | 5 |
| `check` | every ELF file's `RPATH`/`RUNPATH` and where its libraries load from; libsrtp2's crypto library; ODBC, mod_pgsql, `epmd` | 5 |
| `config` | install and fix Kazoo's FreeSWITCH config | 6 |
| `service` | `freeswitch` user, folder ownership, `freeswitch@.service` | 7 |

```sh
./build-freeswitch-1.11.5.sh                         # every section, in order
./build-freeswitch-1.11.5.sh --no-config             # everything except Kazoo's config
./build-freeswitch-1.11.5.sh config                  # (re)apply Kazoo's config only
./build-freeswitch-1.11.5.sh --force-config config   # replace the config, keeping a backup
./build-freeswitch-1.11.5.sh configure build check   # re-run just these, in order
./build-freeswitch-1.11.5.sh --from build            # build and every section after it
./build-freeswitch-1.11.5.sh --list                  # section names
./build-freeswitch-1.11.5.sh --help                  # all options
```

- **Sections always run in the table's order,** whatever order you name them in.
- **Skip flags:** `--no-packages`, `--no-sounds`, `--no-config` and
  `--no-service` drop those sections from a full run or a `--from` run. A
  section you name explicitly runs anyway.
- **Force flags:** `--force-deps` rebuilds the libraries even if they're
  installed. `--force-config` replaces an existing Kazoo config; the old
  `conf/` is moved to `conf.bak-<date>` first, never deleted. FreeSWITCH's
  sample config is kept the same way when Kazoo's config is first installed.
- **Every option has an environment variable,** shown in `--help` (e.g.
  `INSTALL_CONFIG=0` is `--no-config`). The version settings (`FSVER`,
  `LIBKS_TAG`, `SOFIA_TAG`, `SPANDSP_TAG`, `SWC_TAG`, `LIBSRTP_TAG`,
  `LIBBACKTRACE_REF` (empty = libbacktrace's default branch at clone time),
  `MOD_KAZOO_REF`, `MOD_KAZOO_BRANCH`), `KAZOO_COOKIE` and `PREV_FSROOT` are
  environment variables only:
  `MOD_KAZOO_REF=4.4 ./build-freeswitch-1.11.5.sh --from source`.
- **Pinned commits.** `PINNED_COMMITS` holds each tag's known commit. After
  every checkout the script stops if a listed tag points anywhere else, and
  prints the commit of any tag it doesn't list, so you can add it. mod_kazoo
  and libbacktrace are pinned by commit directly, so they can't move; the
  `source` section warns when OpenKazoo's `4.4` branch has commits past the
  mod_kazoo pin (step 3).
- **A section checks that earlier ones have run.** `configure` stops if there's
  no source or no libraries, `build` if configure hasn't run, `config` and
  `check` if nothing is installed. Each message names the section to run first.
- **Every run is safe to repeat.** Clones are reused and brought to the
  requested ref, installed libraries are skipped, and an existing config is left
  alone unless you force it. Each run writes its own log,
  `/usr/src/fs-<version>/build-<date>.log`, and lists its warnings at the end.
- **Not yet run end to end.** Neither the script nor this versioned layout
  (private `deps/`, `RPATH`, `--prefix` with `--disable-fhs`, template unit) has
  been through a full build yet. The script passes `bash -n`; its section
  selection, the config section's skip and backup paths, and its
  `modules.conf` and config edits were tested on sample files. The libsrtp
  build commands were run on their own (v2.8.3: shared library, OpenSSL,
  AES-GCM, `RPATH` set), the commit check was tested on a local repository,
  including a moved tag, and the mod_kazoo branch check against the real
  `4.4` branch and a local one that had moved on. Read its warnings and the
  step 5 checks closely on the first run.

```bash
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
```