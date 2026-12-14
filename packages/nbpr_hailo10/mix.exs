defmodule Nbpr.Hailo10.MixProject do
  use Mix.Project

  # The HailoRT release this package builds: the 5.x line, which supports the Hailo-10H and dropped Hailo-8/8L.
  # Vendored, so Renovate can't watch it: keep this and `HAILORT_VERSION` in
  # `priv/buildroot/package/hailort/hailort.mk` in step by hand.
  @version "5.3.0"

  def project do
    [
      app: :nbpr_hailo10,
      version: normalise_version(@version),
      elixir: "~> 1.16",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "HailoRT runtime, PCIe driver and firmware for Hailo-10H AI accelerators",
      package: [
        # What the source-built artefact carries: libhailort and hailortcli (MIT,
        # with BSD, MIT and MPL-2.0 third-party code compiled in), the
        # hailo1x_pci driver (GPL-2.0) and Hailo's firmware under its own EULA.
        # None of it is in the Hex package, and the package is never prebuilt.
        licenses: ["MIT", "GPL-2.0-only", "BSD-3-Clause", "BSD-2-Clause", "MPL-2.0", "CC0-1.0"],
        links: %{
          "GitHub" => "https://github.com/jimsynz/nbpr",
          "HailoRT" => "https://github.com/hailo-ai/hailort",
          "hailort-drivers" => "https://github.com/hailo-ai/hailort-drivers"
        }
      ]
    ]
  end

  def application do
    # The generated NBPR.Hailo10.Application insmods hailo1x_pci at boot on a Nerves
    # target, and does nothing on the host.
    [
      mod: {NBPR.Hailo10.Application, []},
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      # **`br_packages:`, `rootfs_paths:` and `redistribute:` are `:nbpr` 0.8.0's.**
      # An older `:nbpr` refuses them as unknown options.
      nbpr_dep(:nbpr, "~> 0.8"),
      # The `insmod`/`modinfo` that NBPR.Runtime.load_kernel_module!/2 loads
      # hailo1x_pci with: it isn't in the system's modules.dep, so `modprobe` can't.
      nbpr_dep(:nbpr_kmod, "~> 34.2")
    ]
  end

  # Path dep for local dev (sibling in the workspace); Hex requirement
  # when publishing. Hex publish forbids path deps, so we switch the
  # spec only when the workflow asks for it.
  defp nbpr_dep(name, requirement) do
    case System.get_env("NBPR_RELEASE") do
      "1" -> {name, requirement}
      _ -> {name, path: nbpr_dep_path(name)}
    end
  end

  defp nbpr_dep_path(:nbpr), do: "../../nbpr"
  defp nbpr_dep_path(name) when is_atom(name), do: "../" <> Atom.to_string(name)

  # Renovate writes Buildroot's upstream version straight into @version,
  # and Buildroot's versions aren't semver: they can be short (`2.92`),
  # carry a fourth component (`3.1.4.1`) or a patchlevel suffix
  # (`7.1.2-26`). hex.pm takes exactly MAJOR.MINOR.PATCH — it rejects
  # build metadata outright, and a pre-release is invisible to a `~>`
  # requirement — so pad what's short and drop a trailing numeric
  # packaging component. `NBPR.Version` documents the rules and the cost.
  defp normalise_version(version) do
    upstream = ~r/^0*(?<major>\d+)(?:\.0*(?<minor>\d+))?(?:\.0*(?<patch>\d+))?(?:[.-]\d+)*$/

    case Regex.named_captures(upstream, version) do
      %{"major" => major, "minor" => minor, "patch" => patch} ->
        Enum.map_join([major, minor, patch], ".", fn
          "" -> "0"
          segment -> segment
        end)

      nil ->
        version
    end
  end
end
