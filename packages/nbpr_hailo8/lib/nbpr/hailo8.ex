defmodule NBPR.Hailo8 do
  @moduledoc """
  NBPR package for the [Hailo-8 / 8L](https://hailo.ai/) AI accelerator family
  (e.g. the Raspberry Pi AI Kit / AI HAT+).

  > #### Not yet inference-validated on hardware {: .warning}
  >
  > Inference through this package has not yet been validated on Hailo-8
  > hardware. Its Hailo-10H counterpart (`:nbpr_hailo10`) is validated
  > end-to-end on device.

  Ships, version-matched to HailoRT 4.24.0:

  - **`libhailort`** — the userspace runtime, plus the `libspdlog` and
    `libprotobuf-lite` shared objects it links against. Routed to `/usr/lib`
    (the dynamic loader's default path), so both spawned binaries and NIFs
    linking `-lhailort` resolve them with no extra setup.
  - **`hailo_pci`** — the out-of-tree PCIe kernel module, built against the
    active Nerves system's kernel. Shipped in `priv/` and `insmod`'d at boot
    by the generated `NBPR.Hailo8.Application` (it isn't in the base system's
    `modules.dep`, so `modprobe` can't find it by name).
  - **Hailo-8 firmware** — installed to `/lib/firmware/hailo/hailo8_fw.bin`
    where the in-kernel firmware loader finds it when the driver probes.
  - **Dev headers + `libhailort.so`** in the staging slice, which
    `mix nbpr.fetch` installs under `_build` for a consumer NIF to
    cross-compile against. None of it ships in the firmware.

  This is the Hailo-8 half of the chip-bifurcated HailoRT line. Hailo dropped
  Hailo-8/8L support in the v5 runtime/driver used by the Hailo-10H, so the two
  chips need separate, incompatible package sets — see `:nbpr_hailo10` for the
  Hailo-10H counterpart.

  > #### One hailo package per firmware image {: .warning}
  >
  > `:nbpr_hailo8` and `:nbpr_hailo10` must not be installed in the same
  > firmware: both route helper libraries with identical sonames
  > (`libprotobuf-lite.so.32`, `libspdlog`) to `/usr/lib`, so `mix nbpr.fetch`
  > refuses to install both. Build one image per chip.

  ## Usage

  Add to your firmware project (with `:nbpr` and the `nbpr.fetch` alias
  installed via `mix igniter.install nbpr`):

      {:nbpr_hailo8, "~> 4.24"}

  The driver loads at boot.

  It's never prebuilt: Hailo's firmware EULA only lets a purchaser of Hailo
  hardware redistribute the firmware. Your project source-builds the package,
  and its Buildroot downloads the firmware and the EULA from Hailo. The first
  build compiles the system's kernel for the driver, so it takes a while.

  Runs on a Pi 5 (`nerves_system_rpi5`), and more slowly on a Pi 4-family
  board with a PCIe slot (`nerves_system_rpi4` on a CM4 carrier, say).

  ## NIFs

  `libhailort` is on the loader's default path, so a NIF links `-lhailort`
  and needs nothing at runtime. To compile, it needs the headers and
  `libhailort.so` from the artefact's staging slice, which `mix nbpr.fetch`
  installs under the project's build dir (`Mix.Tasks.Nbpr.Fetch.staging_dir_for/1`)
  and never into the firmware:

      # config/target.exs
      staging =
        Path.expand(
          "../_build/\#{config_target()}_\#{config_env()}/nbpr/staging/nbpr_hailo8",
          __DIR__
        )

      if File.dir?(staging) do
        config :my_hailo_nif,
          hailort_include_dir: Path.join(staging, "usr/include"),
          hailort_lib_dir: Path.join(staging, "usr/lib")
      end

  **The guard is there because of build order.** `mix nbpr.fetch` runs from
  the `firmware` alias, after Mix has compiled every dependency, so on a clean
  build the NIF compiles before staging exists. A NIF that builds nothing when
  it isn't given an include dir gets through that first pass; recompile it
  once staging is there:

      mix firmware
      mix deps.compile my_hailo_nif --force
      mix firmware
  """

  use NBPR.BrPackage,
    version: 1,
    br_external_path: "buildroot",
    # Dependency order: spdlog (build dep of hailort) → hailort → firmware →
    # PCIe driver (depends on hailort + the kernel).
    br_packages: ["spdlog_hailort", "hailort", "hailort-firmware", "hailort-drivers"],
    description: "HailoRT runtime, PCIe driver and firmware for Hailo-8/8L AI accelerators",
    homepage: "https://github.com/hailo-ai/hailort",
    kernel_modules: ["hailo_pci"],
    # Firmware goes where the in-kernel loader looks; the shared libraries go
    # to /usr/lib, the loader's default path, so a NIF linking -lhailort
    # resolves them with no loader tricks. This is why only one hailo package
    # can ship per firmware image (see moduledoc).
    rootfs_paths: ["lib/firmware", "usr/lib"],
    # Hailo's firmware EULA only lets a purchaser of Hailo hardware
    # redistribute the firmware, so nothing prebuilt is published; each
    # consumer's own Buildroot downloads it from Hailo.
    redistribute: false
end
