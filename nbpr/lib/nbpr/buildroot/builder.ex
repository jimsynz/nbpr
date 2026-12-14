defmodule NBPR.Buildroot.Builder do
  @moduledoc """
  Source-builds an NBPR package artefact tarball end-to-end.

  Driven from both `Mix.Tasks.Nbpr.Build` (CLI) and `Mix.Tasks.Nbpr.Fetch`'s
  fallback path (when no prebuilt artefact is published for the active
  (system, system_version, build_opts) tuple).

  Pipeline:

    1. Discover `deps/nerves_system_br/` and read the pinned BR version.
    2. Ensure the patched BR source tree at
       `$NERVES_DATA_DIR/nbpr/buildroot/<version>/`.
    3. Render a defconfig that layers the package + its `build_opts` on top
       of the active system's `nerves_defconfig`.
    4. Run BR (`<pkg>-dirclean && <pkg>`) against a stable per-(system,
       system-version, BR-version) output dir, in Docker on non-Linux hosts — once per
       Buildroot package, for a vendored tree that lists several.
    5. Filter per-package output via BR's files-list (runtime-only), merging
       the packages' outputs and moving `rootfs_paths` out of the target tree.
    6. Pack into the canonical artefact tarball at `output_dir/`.

  Returns the absolute path to the produced tarball.
  """

  alias NBPR.Buildroot
  alias NBPR.Buildroot.{Build, Defconfig, Harvest, Source, SystemSource}
  alias NBPR.Pack

  @doc """
  Builds the artefact for `pkg` against `inputs.system_app`/`system_version`,
  with `inputs.build_opts` applied. `system` locates the system's source; see
  `NBPR.Buildroot.SystemSource.ensure!/2`. Writes the tarball into `output_dir` and
  returns its absolute path.

  `inputs` is the standard `t:NBPR.Artifact.build_inputs/0` map (the same one
  used for cache-key/manifest computation in the fetch path).
  """
  @spec build!(NBPR.Package.t(), NBPR.Artifact.build_inputs(), SystemSource.system(), Path.t()) ::
          Path.t()
  def build!(%NBPR.Package{} = pkg, %{} = inputs, system, output_dir)
      when is_binary(output_dir) do
    # Validate opt-in publishing before spending time on a source build.
    NBPR.Artifact.Registry.publish_site!()
    File.mkdir_p!(output_dir)

    Mix.shell().info("[nbpr] source-building #{inputs.package_name} #{inputs.package_version}")

    br_source = ensure_br_source!()

    system_source_path = SystemSource.ensure!(system, inputs.system_version)

    ensure_libc_supported!(pkg, system_source_path, inputs.system_app)

    {:ok, nerves_system_br_path} = Buildroot.nerves_system_br_path()
    {:ok, br_version} = Buildroot.br_version(nerves_system_br_path)

    output_dir_br = stable_output_dir(inputs.system_app, inputs.system_version, br_version)
    defconfig_text = render_defconfig!(pkg, system_source_path, br_source, inputs.build_opts)

    # **`BR2_EXTERNAL` takes more than one tree, separated by colons.** A vendored
    # package brings its own, and the system's has to stay: it is where the Nerves
    # packages that the system's defconfig names are declared.
    external_tree = NBPR.Package.external_tree(pkg)

    extra_env = [
      {"NERVES_DEFCONFIG_DIR", system_source_path},
      {"BR2_EXTERNAL",
       Enum.join(Enum.reject([nerves_system_br_path, external_tree], &is_nil/1), ":")}
    ]

    deps_path = Mix.Project.deps_path()
    mounts = Enum.reject([deps_path, external_tree], &is_nil/1)

    build_one = fn br_name ->
      br_source
      |> Build.build!(output_dir_br, defconfig_text, br_name, extra_env, extra_mounts: mounts)
      |> Harvest.harvest!(br_name)
    end

    tarball =
      case {NBPR.Package.br_names(pkg), pkg.rootfs_paths} do
        # One Buildroot package and nothing routed: its harvest is the artefact.
        {[br_name], []} ->
          Pack.pack!(inputs, build_one.(br_name), output_dir)

        {br_names, rootfs_paths} ->
          pack_merged!(inputs, br_names, rootfs_paths, build_one, output_dir)
      end

    NBPR.Artifact.Registry.publish_after_build!(inputs, tarball)
    tarball
  end

  # Builds each Buildroot package in order, overlaying its harvest onto one
  # tree, then routes `rootfs_paths` out of that tree's target and packs it.
  # Each harvest is merged before the next build starts, because the Shell
  # backend clears its extract dir at the start of every build.
  defp pack_merged!(inputs, br_names, rootfs_paths, build_one, output_dir) do
    merged = Path.join(output_dir, ".merged-#{inputs.package_name}")
    File.rm_rf!(merged)

    try do
      Enum.each(br_names, &Harvest.merge_into!(build_one.(&1), merged))
      Pack.pack!(inputs, Harvest.route_rootfs!(merged, rootfs_paths), output_dir)
    after
      File.rm_rf!(merged)
    end
  end

  @doc """
  Returns the stable per-(system, system-version, BR-version) BR output dir.
  Builds for the same system release reuse the toolchain and unchanged packages.
  Different system releases must use separate trees: Buildroot does not
  invalidate built packages when their configuration changes, so sharing a tree
  can compile kernel modules against a previous release's kernel.

  Legacy output dirs without a system version (and their container volumes)
  are no longer reused and can be removed manually. Previously cached or
  published artefacts are unaffected; incorrect artefacts must be removed
  and rebuilt.
  """
  @spec stable_output_dir(atom(), String.t(), String.t()) :: Path.t()
  def stable_output_dir(system_app, system_version, br_version)
      when is_atom(system_app) and is_binary(system_version) and is_binary(br_version) do
    Path.join([data_dir(), "nbpr", "build", "#{system_app}-#{system_version}-#{br_version}"])
  end

  defp data_dir do
    cond do
      dir = System.get_env("NERVES_ARTIFACTS_DIR") ->
        dir

      true ->
        base =
          System.get_env("XDG_DATA_HOME") ||
            Path.join(System.user_home!(), ".local/share")

        Path.join(base, "nerves")
    end
  end

  @doc """
  The C library a system's toolchain targets, read from its `nerves_defconfig`.

  Buildroot's own kconfig is the source of truth here rather than the
  toolchain's name, since that's what decides which libc the package is
  actually compiled against. Anything that isn't explicitly musl is treated as
  glibc, which is every Nerves system bar `x86_64`.
  """
  @spec libc_of_system(Path.t()) :: NBPR.Package.libc()
  def libc_of_system(system_source_path) do
    defconfig = Path.join(system_source_path, "nerves_defconfig")

    case File.read(defconfig) do
      {:ok, contents} ->
        if contents =~ ~r/^BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y$/m, do: :musl, else: :gnu

      {:error, _} ->
        :gnu
    end
  end

  @doc """
  Raises when `pkg` declares the system's libc unsupported.

  Refuses the combination before Buildroot spends ten minutes proving it in a
  compile error. The prebuild matrix already leaves these out of CI, so this
  guard is for a consumer whose `mix firmware` falls through to a source
  build.
  """
  @spec ensure_libc_supported!(NBPR.Package.t(), Path.t(), atom()) :: :ok
  def ensure_libc_supported!(pkg, system_source_path, system_app) do
    libc = libc_of_system(system_source_path)

    if libc in pkg.unsupported_libc do
      Mix.raise("""
      #{pkg.name} cannot be built against #{libc}.

      #{system_app} uses #{libc}, and this package declares
      `unsupported_libc: #{inspect(pkg.unsupported_libc)}` — upstream code that
      doesn't compile there, rather than something nbpr chooses not to build.
      See `#{inspect(pkg.module)}`'s documentation for the specifics.

      Either drop #{pkg.name} from this firmware's dependencies, or target a
      system whose toolchain uses a supported libc.
      """)
    end

    :ok
  end

  defp render_defconfig!(pkg, system_source_path, br_source, build_opts) do
    sys_defconfig = Path.join(system_source_path, "nerves_defconfig")

    unless File.regular?(sys_defconfig) do
      Mix.raise("system defconfig not found at #{sys_defconfig}")
    end

    Defconfig.render!(pkg, sys_defconfig, br_source, build_opts)
  end

  defp ensure_br_source! do
    {:ok, system_br_path} = require_nerves_system_br!()
    {:ok, br_version} = require_br_version!(system_br_path)
    {:ok, patches_dir} = require_patches!(system_br_path)

    Mix.shell().info(
      "[nbpr] ensuring BR #{br_version} source cache (one-time download if needed)"
    )

    Source.ensure!(br_version, patches_dir)
  end

  defp require_nerves_system_br! do
    case Buildroot.nerves_system_br_path() do
      {:ok, path} ->
        {:ok, path}

      {:error, _} ->
        Mix.raise(
          "deps/nerves_system_br not found; run `mix deps.get` first or check your mix.exs"
        )
    end
  end

  defp require_br_version!(system_br_path) do
    case Buildroot.br_version(system_br_path) do
      {:ok, version} -> {:ok, version}
      {:error, reason} -> Mix.raise("could not read BR version: #{inspect(reason)}")
    end
  end

  defp require_patches!(system_br_path) do
    case Buildroot.patches_path(system_br_path) do
      {:ok, dir} -> {:ok, dir}
      {:error, _} -> Mix.raise("BR patches dir missing at #{system_br_path}/patches/buildroot")
    end
  end
end
