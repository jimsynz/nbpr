defmodule NBPR.Hailo10 do
  @moduledoc """
  NBPR package for the [Hailo-10H](https://hailo.ai/) AI accelerator
  (e.g. the Raspberry Pi AI HAT+ 2 / "AI Kit 2").

  > #### Hardware-validated on a Hailo-10H {: .info}
  >
  > Builds for `nerves_system_rpi5` and runs end-to-end on real hardware —
  > `hailo1x_pci` probes `1e60:45c4`, loads the SOC firmware over PCIe, creates
  > `/dev/h1x-0`, and inference through `libhailort` has been validated on
  > device. The firmware installs to `/lib/firmware/hailo/hailo10h/` (the exact
  > path the driver's `request_firmware()` uses).

  Ships, version-matched to HailoRT 5.3.0 (the `master`/v5 line):

  - **`libhailort`** (v5) plus its `libspdlog` / `libprotobuf-lite` deps.
  - **`hailo1x_pci`** — the v5 PCIe kernel module (distinct module name from the
    Hailo-8 `hailo_pci`), built against the active Nerves system kernel and
    `insmod`'d at boot.
  - **Hailo-10H firmware bundle** (u-boot, SCU, fitImage, signed DTBs) under
    `/lib/firmware/hailo/`.
  - **Dev headers + `libhailort.so`** in the staging slice, which
    `mix nbpr.fetch` installs under `_build` for a consumer NIF to
    cross-compile against. None of it ships in the firmware.

  This is the Hailo-10H half of the chip-bifurcated HailoRT line; the Hailo-8/8L
  counterpart is `:nbpr_hailo8`. The two runtimes and drivers are incompatible.

  > #### One hailo package per firmware image {: .warning}
  >
  > `:nbpr_hailo8` and `:nbpr_hailo10` must not be installed in the same
  > firmware: both route helper libraries with identical sonames
  > (`libprotobuf-lite.so.32`, `libspdlog`) to `/usr/lib`, so `mix nbpr.fetch`
  > refuses to install both. Build one image per chip.

  ## Usage

      {:nbpr_hailo10, "~> 5.3"}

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
          "../_build/\#{config_target()}_\#{config_env()}/nbpr/staging/nbpr_hailo10",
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
    br_packages: ["spdlog_hailort", "hailort", "hailort-firmware", "hailort-drivers"],
    description: "HailoRT v5 runtime, PCIe driver and firmware for Hailo-10H AI accelerators",
    homepage: "https://github.com/hailo-ai/hailort",
    kernel_modules: ["hailo1x_pci"],
    # Firmware goes where the in-kernel loader looks; the shared libraries go
    # to /usr/lib, the loader's default path, so a NIF linking -lhailort
    # resolves them with no loader tricks. This is why only one hailo package
    # can ship per firmware image (see moduledoc).
    rootfs_paths: ["lib/firmware", "usr/lib"],
    # Hailo's firmware EULA only lets a purchaser of Hailo hardware
    # redistribute the firmware, and the Hailo-10H bundle also carries GPL
    # software (U-Boot, Linux, busybox) with no source alongside it. Nothing
    # prebuilt is published; each consumer's own Buildroot downloads it.
    redistribute: false
end
