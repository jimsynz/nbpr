# How to add a Buildroot package to NBPR

This guide takes you from "I want some upstream binary in my Nerves
rootfs" to "the binary is published to hex.pm as `:nbpr_<name>`". It
assumes you know what Nerves and Buildroot are, can
build a Nerves firmware, and have a clone of this repo.

If the package isn't in upstream Buildroot mainline, this flow won't
work — `mix nbpr.new` reads metadata from a mainline Buildroot tree.
Skip to [Vendored packages](#vendored-packages) at the end instead.

## Prerequisites

- A clone of [`jimsynz/nbpr`](https://github.com/jimsynz/nbpr).
- Elixir 1.16+ and OTP 27+.
- A Nerves target you can build against (`rpi4`, `bbb`, etc. — pick one
  you have hardware for, or use `qemu_arm` for a host-only smoke test).
- Docker installed locally if you're not on Linux. The source-build path
  uses the canonical Nerves build container.

## 1. Confirm the package is in upstream Buildroot

Open `deps/nerves_system_br/` after `mix deps.get` and check
`package/<name>/`:

    ls deps/nerves_system_br/package/<name>/

You should see at minimum a `<name>.mk` and a `Config.in`. If the
directory doesn't exist, look one level deeper before concluding the
package isn't in mainline:

    ls -d deps/nerves_system_br/package/*/<name>/

Some packages live under a parent directory — `fftw-single` under
`fftw`, every `xlib_*` under `x11r7`, the `qt5*` and `gst1-*` families.
Those are still mainline packages and NBPR builds them, but the
generator can't look their metadata up; see step 3. If neither path
exists, the package isn't in mainline — stop here and follow the
vendored-package guide instead.

## 2. Resolve deps for a target

The generator reads the Buildroot pin from the workspace's `deps/`. Pull
those in:

    MIX_TARGET=rpi4 mix deps.get

Any real target works — pick one that's already in the workspace
`mix.exs` `deps()`. The first run downloads ~50 MB of Buildroot source
into `~/.local/share/nerves/nbpr/`; subsequent `mix nbpr.new` runs reuse
the cache.

## 3. Scaffold the package

Run the generator with the upstream Buildroot package name (no `nbpr_`
prefix — the generator adds it):

    mix nbpr.new <name>

This creates `packages/nbpr_<name>/` with:

- `mix.exs` — version, licence, description, dependency on `:nbpr` and
  any auto-detected `:nbpr_*` siblings already in the workspace.
- `lib/nbpr/<name>.ex` — the package's metadata module, doing
  `use NBPR.BrPackage`.
- `README.md` — stub with upstream description and links.
- `test/` — a smoke test asserting the metadata is well-formed.

The generator pre-fills the upstream version, SPDX-validated licences,
homepage, and description directly from the Buildroot tree. You don't
edit those by hand.

If a Buildroot licence string isn't a valid SPDX identifier (e.g.
`GPL-2.0+`), the generator stops and prints suggestions. Re-run with
`--licenses "GPL-2.0-or-later"` to override.

## 4. Review auto-detected sibling dependencies

The generator parses the upstream package's `_DEPENDENCIES` and
`select BR2_PACKAGE_*` directives. For each dep it finds:

- If `packages/nbpr_<dep>/` already exists in the workspace, the dep is
  added to the new package's `mix.exs` automatically.
- If not, the generator prints a warning listing the unresolved deps.

You decide what to do with each unresolved dep:

- **Provided by the base Nerves system** (`ncurses`, `openssl`, `zlib`,
  `libc`, etc.) — ignore. They're already in the rootfs.
- **Not provided by base, not yet packaged in NBPR** — go scaffold them
  too, recursively. `mix nbpr.new <dep>` for each, then come back and
  add them to your package's deps via the same `nbpr_dep/2` helper.

## 5. Declare daemons, kernel modules, and build options

Open `lib/nbpr/<name>.ex`. The default scaffold gives you:

```elixir
defmodule NBPR.<Name> do
  @moduledoc "..."

  use NBPR.BrPackage,
    version: 1,
    br_package: "<name>",
    description: "...",
    artifact_sites: [{:ghcr, "ghcr.io/<owner>/<repo>"}]
end
```

Extend it as the package needs. The full option schema is in
`NBPR.BrPackage`'s moduledoc. The common extensions are:

- **Daemons** (the package runs a long-lived process like `dnsmasq`) —
  add a `daemons:` declaration. See `NBPR.BrPackage`'s moduledoc for
  the schema; `:nbpr_dnsmasq` is the canonical example.
- **Kernel modules** (out-of-tree `.ko` files) — add a `kernel_modules:`
  declaration, and add `:nbpr_kmod` to the package's deps (it ships
  the `insmod`/`modinfo` tools that stock Nerves systems lack). The
  macro generates an `Application` that loads each module at boot via
  `NBPR.Runtime.load_kernel_module!/2`.
- **Build options** (Buildroot kconfig you want to expose to consumers,
  e.g. `--enable-fips`) — add a `build_opts:` schema. Consumers
  override via their app's `config/target.exs` per target.

Per-extension how-tos for each of these are on the to-do list. For now,
follow the schema in `NBPR.BrPackage`'s moduledoc and copy from an
existing package that does the same thing.

For a basic CLI-tool package (jq, htop, strace), no extra declarations
are needed.

## 6. Build locally to verify

From the workspace root:

    MIX_TARGET=rpi4 mix nbpr.build NBPR.<Name> -o /tmp/build

On first run this pulls the Nerves build container (~1 GB), then runs
Buildroot for the package. Subsequent runs are faster — Buildroot
caches its working tree per target/system-version.

A successful build leaves a `nbpr_<name>-<version>-<system>-<key>.tar.gz`
in `/tmp/build`. If the tarball is there, the package built. If not,
the build runner prints the offending step. Buildroot's per-package
logs live under `~/.local/share/nerves/nbpr/build/<system>-<system-vsn>-<br-vsn>/`
— `<package>-build.log` and friends usually point at the root cause.

## 7. Smoke-test in a Nerves project

Point a real Nerves project at your local checkout via a path-dep:

```elixir
# In your test Nerves project's mix.exs
defp deps do
  [
    # ...
    {:nbpr, path: "../path/to/nbpr/nbpr"},
    {:nbpr_<name>, path: "../path/to/nbpr/packages/nbpr_<name>"}
  ]
end
```

Then `mix firmware` and deploy. On the device, exercise the binary via
`System.cmd/2` (or, for daemon-bearing packages, confirm the daemon
module is supervised and running).

## 8. Open a PR

Commit conventions (also documented in
[CONTRIBUTING.md](../../CONTRIBUTING.md)):

- Conventional commits: `improvement(packages): add nbpr_<name>`.
- One commit per logical change. Don't squash unrelated work.
- Don't bypass commit hooks.

CI builds what the diff implies. A new package directory means your
package is built for every target in the workspace `@prebuild_systems`
map; a library change instead takes smoke coverage across all packages on
one target. If anything fails, the PR shouldn't merge.

The full cross-product isn't what a diff runs, but it does still fit: the
build fans out as a two-level matrix, one outer slice per target and an
inner matrix of that target's packages. GitHub caps a *single job's*
strategy at 256 configurations, and each slice is its own job with its own
budget, so the ceiling is targets × packages rather than a flat 256 — it
won't need revisiting as packages are added.

To rebuild everything from scratch, dispatch the `build` workflow with
`full` set; narrow it with the `target` or `package` inputs for less. An
oversized single slice would still fail the run at strategy-evaluation
time, which produces no failing *check* and so slips past branch
protection, and `mix nbpr.matrix` refuses to emit one for that reason.

## 9. After merge — automatic release

Once your PR lands on `main`:

1. The build matrix runs for the new package. Successful builds publish
   the prebuilt artefact to GHCR.
2. After the build succeeds, the auto-release workflow detects that the
   package's local `@version` is ahead of Hex (because it's brand-new
   on Hex), creates a `nbpr_<name>-v<version>` tag, and dispatches the
   release workflow.
3. The release workflow publishes the package to hex.pm.

You don't tag or publish manually.

## Common gotchas

- **Packages nested under a parent directory** (`package/fftw/fftw-single/`)
  can't be scaffolded by lookup — the generator reads `package/<name>/`
  and will tell you there's no such Buildroot package. Scaffold with
  `mix nbpr.new <name> --no-lookup --br-package <br-name>` and fill in
  the version, licences, homepage and description by hand from the
  package's `.mk` and `Config.in`. Note that a nested `.mk` often
  defines its version as a reference to the parent's
  (`FFTW_SINGLE_VERSION = $(FFTW_VERSION)`), so the literal you want is
  usually in the parent's `.mk` — and that's the file Renovate has to
  track too. The build side needs nothing extra: the kconfig symbols
  gating a nested package are derived from the Buildroot tree at
  defconfig-render time. `:nbpr_fftw_single` is the worked example.

- **`host-*` dependencies** are build-host-only. The generator filters
  them out automatically; you shouldn't see them in your generated
  `mix.exs`.

- **Conditional `_DEPENDENCIES += foo`** lines (gated by `ifeq` on
  kconfig) are deliberately skipped by the dep parser — they depend on
  user kconfig choices, not intrinsic package wiring. If your package
  needs one of these unconditionally, declare the sibling dep manually
  in `mix.exs` after scaffolding.

- **Make-variable references** like `$(TARGET_NLS_DEPENDENCIES)` in the
  upstream `_DEPENDENCIES` line aren't resolved statically. Same
  workaround as above if the dep is mandatory.

- **Buildroot versions aren't valid Hex semver.** `2.91` is too short,
  `3.1.4.1` too long, `7.1.2-26` carries a patchlevel. The generator
  writes Buildroot's literal into `@version` and generates the coercion
  that derives the Hex version from it, so there's nothing to do by hand.
  Read [Package versioning](../reference/versioning.md) before reaching
  for a version by hand — in particular, a package whose upstream version
  already fills all three numeric positions has no free slot for an
  nbpr-side rebuild, and the padded `2.91.1` case is the exception rather
  than the rule.

- **Buildroot pinning a git snapshot** (`socketcand` is
  `0.6.1-103-g6dd5d33`) is past what any coercion can fix, so the
  generator decouples the two versions instead: `@version` starts at
  `0.1.0` and Buildroot's literal goes into the module's
  `upstream_version:`, which is what the artefact cache key then tracks.
  The generator says so when it does it. Such a package gets no Renovate
  manager — Renovate can't order a version of that shape — so bump both
  by hand when Buildroot moves. `:nbpr_socketcand` is the worked example;
  [Decoupling](../reference/versioning.md#decoupling) is the reasoning.

- **Buildroot package names with hyphens** (e.g. `kernel-modules`) map
  to underscored module names (`NBPR.KernelModules`) and underscored
  Hex package names (`nbpr_kernel_modules`). The generator handles the
  mapping; pass the BR-style hyphenated name to `mix nbpr.new`.

- **Upstream that doesn't build on musl.** `x86_64` is the only musl system
  in the matrix, and pre-C23 code tends to fail there specifically: musl
  doesn't define `__GNU_LIBRARY__`, so vendored compatibility shims fall back
  to K&R declarations that GCC 15 rejects under its C23 default.
  `:nbpr_vorbis_tools` is the worked example. Where the fix belongs upstream
  rather than in a patch we carry, declare `unsupported_libc: [:musl]` — CI
  drops those combinations from the prebuild matrix, and `mix nbpr.build`
  refuses them with the reason instead of letting Buildroot fail deep in a
  compile.

- **Packages that load files from a path fixed at build time** won't find
  them. nbpr installs a package's `target/` files under its own `priv/`,
  and only `PATH`, `LD_LIBRARY_PATH` and declared `runtime_env` are
  rewritten to match — anything that `dlopen`s or `opendir`s a compiled-in
  absolute path is looking at a rootfs location nbpr never populated.
  Check the upstream `.mk` for a `--with-*-dir` or `libdir`-derived path
  before assuming a package works. Where the path is configurable at
  runtime, `runtime_env:` covers it (`:nbpr_iptables` redirects
  `XTABLES_LIBDIR` into its priv dir that way). Where it isn't,
  `:nbpr_libao` is the worked example of the limitation: its output plugins
  live under `/usr/lib/ao/plugins-4` with no override, so only libao's
  built-in drivers work. Fixing that case needs the plugin directory
  installed at its rootfs path via the `rootfs/` artefact slice, which
  `NBPR.Pack` carries but the Buildroot harvest step doesn't populate yet.

## Vendored packages

A package that isn't in Buildroot mainline brings its own Buildroot
external tree. `nbpr_librespot` is the worked example — librespot is
Rust, and nobody has pushed it upstream.

There's no generator for this: `mix nbpr.new` reads metadata out of a
mainline tree, and for a vendored package there is none to read. Copy
the layout instead.

### The layout

The tree lives under the package's `priv/`, because Hex ships `priv`
and the tree has to be there at build time whichever way the package
arrived:

```
packages/nbpr_<name>/
├── lib/nbpr/<name>.ex
├── mix.exs
└── priv/
    └── buildroot/                     <- br_external_path names this
        ├── Config.in
        ├── external.desc
        ├── external.mk
        └── package/<name>/
            ├── Config.in
            └── <name>.mk
```

`external.desc` names the tree, and the name becomes part of the
variable that the other two files use:

```
name: NBPR_<NAME>
desc: <name>, vendored for NBPR because it is not in Buildroot mainline
```

```
source "$BR2_EXTERNAL_NBPR_<NAME>_PATH/package/<name>/Config.in"
```

```
include $(sort $(wildcard $(BR2_EXTERNAL_NBPR_<NAME>_PATH)/package/*/*.mk))
```

### The metadata module

Declare `br_external_path:` instead of `br_package:` — they're
mutually exclusive, and `use NBPR.BrPackage` refuses a module that
names both or neither. The path is **relative to the package's
`priv`**, so it's `"buildroot"` and not an absolute path:

```elixir
use NBPR.BrPackage,
  version: 1,
  br_external_path: "buildroot",
  description: "...",
  homepage: "..."
```

**The Buildroot package name is the NBPR package name.** A mainline
package names `br_package:` because the two can differ — `bluez-alsa`
is `nbpr_bluez_alsa` here, since Hex takes no hyphen. The external
tree is yours, so give the directory under `package/` the same name as
the package and there's nothing to reconcile.

### A tree with several packages

Some upstreams are more than one Buildroot package: a userspace
runtime, the kernel driver it talks to and the firmware that driver
loads, each from its own repository and each with its own `.mk`. Name
them in `br_packages:`, in dependency order, and give their
directories under `package/` whatever names Buildroot should know them
by:

```elixir
use NBPR.BrPackage,
  version: 1,
  br_external_path: "buildroot",
  br_packages: ["spdlog_hailort", "hailort", "hailort-firmware", "hailort-drivers"],
  rootfs_paths: ["lib/firmware", "usr/lib"],
  targets: [:rpi5],
  kernel_modules: ["hailo1x_pci"],
  description: "..."
```

Each one is enabled in the defconfig, built and harvested in turn, and
the harvests merge into one artefact. `br_packages:` is refused on a
mainline package, which builds exactly the one it names.

### Files the rootfs has to hold

A package's target files install into its `priv/`, which is right for
nearly everything and wrong for two kinds of file:

- **Firmware a driver loads.** The kernel's firmware loader searches
  `/lib/firmware` and nowhere else.
- **A library a NIF links.** The `LD_LIBRARY_PATH` that NBPR exports at
  boot reaches programs the BEAM spawns, but the dynamic loader read
  that variable once, when the BEAM started, so a NIF's `dlopen` never
  sees it. The library has to be on the loader's default path.

`rootfs_paths:` names subtrees, relative to `/`, that go to the
firmware's rootfs overlay instead. **The rootfs is shared with every
other package and with the system**: `mix nbpr.fetch` refuses a file
that two packages route with different contents, or that the system
already ships. Route as little as you can, and say in the moduledoc
what can't be installed alongside the package.

### Packages for one board

`targets:` limits the CI prebuild matrix to the boards it names — a
PCIe driver for one board's slot, an accelerator only one SoC has. It
narrows prebuilding and nothing else: a consumer on another target
still gets a source build.

### Packages we can't redistribute

Some packages hold files whose licence doesn't let us ship them, such
as vendor firmware that only a purchaser may redistribute. Set
`redistribute: false`, and declare no `artifact_sites:` or `targets:`.
CI never prebuilds the package, so nothing is published; every consumer
source-builds it, and their own Buildroot downloads those files from the
vendor. A project registry still caches what a consumer builds, since
that copy is theirs.

Buildroot's `<PKG>_REDISTRIBUTE = NO` is narrower: it stops
`legal-info` saving the package's source, and the binaries still ship.
Set both on a vendored package that needs them.

### What the build does differently

Two things, and neither is yours to arrange:

- `BR2_EXTERNAL` gets your tree appended to the system's, separated by
  a colon. The system's has to stay — it's where the Nerves packages
  that the system's defconfig names are declared.
- **No gating symbols are looked up.** Buildroot puts an external
  tree's `Config.in` under its own menu with no enclosing `if`, so the
  chain that `NBPR.Buildroot.Defconfig` walks for a nested mainline
  package isn't there to walk.

Everything else — the defconfig layering, `build_opts` and their
`:br_flag`s, the harvest, the daemon modules, the artefact cache key —
works exactly as it does for a mainline package.

### Keeping it current

Renovate can't watch a vendored `.mk`, so the version in it is yours
to bump. Keep `@version` in `mix.exs` and `<NAME>_VERSION` in the `.mk`
in step: the first is what Hex resolves and the second is what actually
gets built, and a pair that disagree ship a tarball whose version is a
lie.

The artefact cache key sees `br_packages:` and `rootfs_paths:`, but
not the tree's contents. A change to a `.mk` or a patch has to ship
as a new package version, which the key does see; without one, every
cache that holds the old artefact keeps serving it.
