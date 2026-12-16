# nbpr_hailo10

HailoRT runtime, PCIe driver, and firmware for the **Hailo-10H** AI accelerator
(Raspberry Pi AI HAT+ 2), packaged for Nerves via
[NBPR](https://github.com/jimsynz/nbpr).

Tracks HailoRT **5.3.0** (the v5 / `master` line). The Hailo-8/8L counterpart is
[`nbpr_hailo8`](../nbpr_hailo8); the two runtimes are incompatible — Hailo
dropped Hailo-8 support in v5 — and the two packages must not ship in the same
firmware image (both route helper libs with identical sonames to `/usr/lib`).
Build one image per chip.

Validated end-to-end on a Hailo-10H: the package builds for
`nerves_system_rpi5`, `hailo1x_pci` probes the device, the firmware bundle
(u-boot, SCU, fitImage, signed DTBs) loads over PCIe from
`/lib/firmware/hailo/hailo10h/`, `/dev/h1x-0` appears, and inference through
`libhailort` runs on hardware.

## Usage

In a Nerves firmware project that has installed NBPR (`mix igniter.install nbpr`,
which adds `:nbpr` and the `firmware: ["nbpr.fetch", "firmware"]` alias):

```elixir
# mix.exs
{:nbpr_hailo10, "~> 5.3"}
```

The driver loads automatically at boot.

It runs on a Pi 5 (`nerves_system_rpi5`), and more slowly on a Pi 4-family
board with a PCIe slot (`nerves_system_rpi4` on a CM4 carrier, say). It's
never prebuilt (see [Licensing](#licensing)), so your project source-builds
it; the first build compiles the system's kernel for the driver and takes a
while.

### NIFs

At runtime `libhailort` and its helpers sit in `/usr/lib`, the dynamic
loader's default path, so a NIF links `-lhailort` and resolves it like any
system library. To compile, point the NIF at the headers and `libhailort.so`
that `mix nbpr.fetch` installs under the project's build dir (never into the
firmware):

```elixir
# config/target.exs
staging =
  Path.expand(
    "../_build/#{config_target()}_#{config_env()}/nbpr/staging/nbpr_hailo10",
    __DIR__
  )

if File.dir?(staging) do
  config :my_hailo_nif,
    hailort_include_dir: Path.join(staging, "usr/include"),
    hailort_lib_dir: Path.join(staging, "usr/lib")
end
```

The guard is there because of build order: `mix nbpr.fetch` runs from the
`firmware` alias, after Mix has compiled every dependency, so on a clean build
the NIF compiles before staging exists. A NIF that builds nothing when it isn't
given an include dir gets through that first pass; recompile it once staging is
there:

```sh
mix firmware
mix deps.compile my_hailo_nif --force
mix firmware
```

`nbpr_hailo8` and `nbpr_hailo10` must not ship in the same image: they route
helper libraries with identical sonames to `/usr/lib`, so `mix nbpr.fetch`
refuses to install both. Build one firmware image per chip.

## Licensing

`libhailort` and `hailortcli` are MIT, with BSD, MIT, MPL-2.0 (Eigen) and CC0
third-party code compiled in; the `hailo1x_pci` driver is GPL-2.0. Their licence
texts are in the built artefact's `legal-info/`.

The Hailo-10H firmware bundle is proprietary. Hailo's firmware EULA only lets a
purchaser of Hailo hardware redistribute it, with the EULA attached, so this
package is never prebuilt or published. Your Buildroot downloads the bundle and
the EULA from Hailo when it builds the package, and the EULA lands in
`legal-info/` with the rest.

The bundle also contains GPL software that runs on the accelerator: U-Boot SPL,
a Linux kernel and a root filesystem with busybox and bash. Hailo ships no
source or written offer with it. Check your obligations before shipping it in a
product.
