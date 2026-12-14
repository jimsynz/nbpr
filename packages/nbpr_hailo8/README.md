# nbpr_hailo8

HailoRT runtime, PCIe driver, and firmware for the **Hailo-8 / 8L** AI
accelerator family (Raspberry Pi AI Kit, AI HAT+, etc.), packaged for Nerves
via [NBPR](https://github.com/jimsynz/nbpr).

Tracks HailoRT **4.24.0** (the `hailo8` branch of HailoRT — Hailo-8/8L are not
supported by the v5 runtime/driver; for the Hailo-10H see `:nbpr_hailo10`).

Inference through this package has not yet been validated on Hailo-8 hardware;
the Hailo-10H counterpart is validated end-to-end.

## What's in the artefact

| Component | Where it lands | How it's used |
| --- | --- | --- |
| `libhailort.so` (+ `libspdlog`, `libprotobuf-lite`) | `/usr/lib` | on the loader's default path; NIFs link `-lhailort` directly |
| `hailo_pci.ko` | `priv/lib/modules/...` | `insmod`'d at boot by `NBPR.Hailo8.Application` |
| `hailo8_fw.bin` | `/lib/firmware/hailo/` | loaded by the driver on probe |
| headers + `libhailort.so` dev symlink | `_build/<target>_<env>/nbpr/staging/nbpr_hailo8` | NIF cross-compilation; build host only |

The PCIe driver is an out-of-tree kernel module built against the active Nerves
system's kernel. NBPR source-builds the package, which compiles the kernel as a
Buildroot dependency: slow the first time, then cached.

## Usage

In a Nerves firmware project that has installed NBPR (`mix igniter.install nbpr`,
which adds `:nbpr` and the `firmware: ["nbpr.fetch", "firmware"]` alias):

```elixir
# mix.exs
{:nbpr_hailo8, "~> 4.24"}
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
    "../_build/#{config_target()}_#{config_env()}/nbpr/staging/nbpr_hailo8",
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

`libhailort` and `hailortcli` are MIT, with BSD, MIT and MPL-2.0 (Eigen)
third-party code compiled in; the `hailo_pci` driver is GPL-2.0. Their licence
texts are in the built artefact's `legal-info/`.

The Hailo-8 firmware is proprietary. Hailo's firmware EULA only lets a
purchaser of Hailo hardware redistribute it, with the EULA attached, so this
package is never prebuilt or published. Your Buildroot downloads the firmware
and the EULA from Hailo when it builds the package, and the EULA lands in
`legal-info/` with the rest.
