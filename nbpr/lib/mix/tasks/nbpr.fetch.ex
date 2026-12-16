defmodule Mix.Tasks.Nbpr.Fetch do
  @shortdoc "Fetch and stage nbpr package artefacts for the current target"

  @moduledoc """
  Walks the user's loaded applications for nbpr packages, fetches each one's
  artefact tarball for the active Nerves system (if not already cached), and
  copies the artefact's `target/` contents into the package's `priv/` so it
  ships as part of the OTP release.

      mix nbpr.fetch

  Intended to run before `mix firmware`. Recommended wiring:

      aliases: ["firmware": ["nbpr.fetch", "firmware"]]

  ## Discovery

  An nbpr package is detected by:

  1. Its application name starts with `nbpr_`.
  2. The corresponding `NBPR.<Camel>` module exports `__nbpr_package__/0`.

  ## Required environment

  Must be run with `MIX_TARGET` set to a real Nerves target — there's no
  work to do for `:host`. The active Nerves system and version are read
  from `Nerves.Env.system/0`.

  ## See also

  The wider rationale for staging into `priv/` (rather than a rootfs overlay)
  and the runtime `PATH`/`LD_LIBRARY_PATH` setup is in the
  [Packaging model](packaging-model.md) explanation.
  """

  use Mix.Task

  alias NBPR.Artifact
  alias NBPR.Artifact.{Cache, Fetcher, LibCheck, RootfsCheck}
  alias NBPR.Buildroot.Builder
  alias NBPR.Elf

  @requirements ["app.config"]

  @impl Mix.Task
  def run(_args) do
    if Mix.target() == :host do
      Mix.raise("mix nbpr.fetch must run with a real MIX_TARGET; got :host")
    end

    # Rebuilt on every run, so a package dropped from deps leaves no headers
    # behind for a NIF to compile against.
    File.rm_rf!(staging_root())

    system = active_system!()
    system_version = system_version!(system.app)
    packages = discover_packages()

    # **The overlay is rebuilt from scratch on every run**, including one with
    # no packages left, so a file a package stopped routing to the rootfs (or
    # a package dropped from deps) doesn't keep shipping. Nothing else is lost:
    # `mix firmware`, which the `firmware` alias runs next, recreates the dir
    # and rewrites its own `erlinit.config` into it.
    File.rm_rf!(build_rootfs_overlay_dir())

    case packages do
      [] ->
        Mix.shell().info("[nbpr] no nbpr packages in deps; nothing to fetch.")
        :ok

      packages ->
        resolved =
          Enum.map(packages, fn {app, module} ->
            {app, resolve!(app, module, system, system_version)}
          end)

        check_rootfs_collisions!(resolved, system.app)

        Enum.each(resolved, fn {app, cache_dir} ->
          install_target!(cache_dir, app)
          install_staging!(cache_dir, staging_dir_for(app))
          install_rootfs!(cache_dir)
        end)

        Mix.shell().info(
          "[nbpr] installed #{length(packages)} package(s) into priv for " <>
            "#{system.app} #{system_version}."
        )

        check_shared_libraries(packages)
    end
  end

  # Scans the just-staged packages for DT_NEEDED shared libraries that neither
  # the base system nor any nbpr package in this firmware provides, and warns
  # with the full list — so a missing `.so` surfaces at build time rather than
  # one boot at a time. Non-fatal: a gate can come once it's proven out.
  defp check_shared_libraries(packages) do
    # A library a package routes to the rootfs (`rootfs_paths: ["usr/lib"]`)
    # is in no priv/: it's in the overlay, on the loader's default path.
    overlay = build_rootfs_overlay_dir()

    base_dirs =
      LibCheck.base_lib_dirs(apply(Nerves.Env, :system_path, [])) ++
        Enum.filter([Path.join(overlay, "usr/lib"), Path.join(overlay, "lib")], &File.dir?/1)

    cond do
      not Elf.available?() ->
        Mix.shell().info("[nbpr] readelf not found; skipping shared-library check")

      base_dirs == [] ->
        Mix.shell().info("[nbpr] base system libraries not found; skipping shared-library check")

      true ->
        staged = Enum.map(packages, fn {app, _module} -> {app, priv_dir_for(app)} end)

        case LibCheck.missing(base_dirs, staged) do
          [] -> :ok
          missing -> warn_missing_libraries(missing)
        end
    end
  end

  defp warn_missing_libraries(missing) do
    details =
      Enum.map_join(missing, "\n", fn {app, sonames} ->
        "  #{app} requires the following missing shared libraries: #{Enum.join(sonames, ", ")}"
      end)

    Mix.shell().info("""

    Warning: shared libraries required by staged nbpr packages aren't provided
    by the base system or any nbpr package in this firmware:

    #{details}

    Add the nbpr package that ships each library to your deps (or scaffold one
    with `mix nbpr.new <pkg>`); without it the binary will fail to load at
    runtime.
    """)
  end

  @doc false
  @spec derive_module(String.t() | atom()) :: module()
  def derive_module(app) when is_atom(app), do: derive_module(Atom.to_string(app))

  def derive_module(app_name) when is_binary(app_name) do
    short = String.replace_prefix(app_name, "nbpr_", "")
    Module.concat(["NBPR", Macro.camelize(short)])
  end

  @doc false
  @spec priv_dir_for(atom()) :: Path.t()
  def priv_dir_for(app) when is_atom(app) do
    Path.join([Mix.Project.build_path(), "lib", Atom.to_string(app), "priv"])
  end

  @doc """
  Where `mix nbpr.fetch` installs `app`'s staging slice — headers, `.so` dev
  symlinks, pkg-config and CMake files — for a consumer NIF to compile against:
  `<build_path>/nbpr/staging/<app>`, which for a Nerves project is
  `_build/<target>_<env>/nbpr/staging/<app>`.

  It's outside `priv/`, so none of it ships in the firmware.
  """
  @spec staging_dir_for(atom()) :: Path.t()
  def staging_dir_for(app) when is_atom(app) do
    Path.join(staging_root(), Atom.to_string(app))
  end

  defp staging_root, do: Path.join([Mix.Project.build_path(), "nbpr", "staging"])

  @doc false
  @spec build_rootfs_overlay_dir() :: Path.t()
  def build_rootfs_overlay_dir do
    Path.join([Mix.Project.build_path(), "nerves", "rootfs_overlay"])
  end

  defp active_system! do
    unless Code.ensure_loaded?(Nerves.Env) do
      Mix.raise("Nerves.Env is not loaded; ensure :nerves is a project dep")
    end

    case apply(Nerves.Env, :system, []) do
      nil ->
        Mix.raise(
          "no Nerves system found for target #{inspect(Mix.target())}; " <>
            "ensure the right `nerves_system_*` dep is in mix.exs"
        )

      system ->
        Map.take(system, [:app, :path, :dep])
    end
  end

  defp system_version!(system_app) do
    case Application.spec(system_app, :vsn) do
      nil -> Mix.raise("could not read version of #{inspect(system_app)}")
      vsn -> to_string(vsn)
    end
  end

  defp discover_packages do
    for {app, _, _} <- Application.loaded_applications(),
        app != :nbpr,
        app_name = Atom.to_string(app),
        String.starts_with?(app_name, "nbpr_"),
        module = derive_module(app_name),
        Code.ensure_loaded?(module),
        function_exported?(module, :__nbpr_package__, 0),
        do: {app, module}
  end

  # Fetches or builds the package's artefact into the cache and returns its
  # extracted dir. Nothing is installed yet: every package is resolved before
  # any of them is, so rootfs collisions are caught before the overlay changes.
  defp resolve!(app, module, system, system_version) do
    pkg = module.__nbpr_package__()
    package_version = to_string(Application.spec(app, :vsn))

    inputs = %{
      package_name: Atom.to_string(app),
      package_version: package_version,
      system_app: system.app,
      system_version: system_version,
      build_opts: resolve_build_opts(pkg, app),
      upstream_version: pkg.upstream_version,
      br_packages: pkg.br_packages,
      rootfs_paths: pkg.rootfs_paths
    }

    unless Cache.valid?(inputs) do
      tarball = fetch_or_build!(pkg, inputs, system)
      :ok = Cache.extract!(tarball, inputs)
    end

    Artifact.cache_dir(inputs)
  end

  defp check_rootfs_collisions!(resolved, system_app) do
    routed =
      for {app, cache_dir} <- resolved,
          rootfs = Path.join(cache_dir, "rootfs"),
          File.dir?(rootfs),
          do: {app, rootfs}

    if routed != [] do
      case RootfsCheck.collisions(routed, system_rootfs_files()) do
        [] -> :ok
        collisions -> raise_rootfs_collisions!(collisions, system_app)
      end
    end
  end

  defp system_rootfs_files do
    squashfs =
      case apply(Nerves.Env, :system_path, []) do
        nil -> nil
        system_path -> Path.join([system_path, "images", "rootfs.squashfs"])
      end

    case RootfsCheck.system_files(squashfs) do
      {:ok, files} ->
        files

      {:error, reason} ->
        Mix.shell().info(
          "[nbpr] #{reason}; not checking rootfs-routed files against the system's rootfs"
        )

        MapSet.new()
    end
  end

  defp raise_rootfs_collisions!(collisions, system_app) do
    details =
      Enum.map_join(collisions, "\n", fn {path, owners} ->
        names = Enum.map(owners, &owner_name(&1, system_app))
        "  /#{path}: #{Enum.join(names, ", ")}"
      end)

    Mix.raise("""
    nbpr packages route files to the rootfs that something else already ships:

    #{details}

    Only one copy of each can be in the firmware. Drop one of the clashing
    packages from your deps; a package that clashes with the system needs
    fixing by its maintainer.
    """)
  end

  defp owner_name(:system, system_app), do: "#{system_app}'s own rootfs"
  defp owner_name(app, _system_app), do: Atom.to_string(app)

  defp fetch_or_build!(pkg, inputs, system) do
    Mix.shell().info("[nbpr] fetching #{inputs.package_name}-#{inputs.package_version}...")

    try do
      Fetcher.fetch!(inputs, pkg.artifact_sites)
    rescue
      e in RuntimeError ->
        Mix.shell().info("[nbpr] no prebuilt artefact found; falling back to source-build")

        Mix.shell().info("[nbpr] (fetch error: #{first_line(Exception.message(e))})")

        output_dir = Path.join(Mix.Project.build_path(), "nbpr")
        Builder.build!(pkg, inputs, system, output_dir)
    end
  end

  defp first_line(msg) do
    msg |> String.split("\n", trim: true) |> List.first() || msg
  end

  # Merges user overrides from `Application.get_env/2` on top of the
  # package's NimbleOptions defaults, then validates. The result becomes
  # part of the artefact cache key — so a package with
  # `build_opts: [curl_cli: [default: true, ...]]` resolves the same key
  # whether or not the user set anything, which keeps `mix nbpr.fetch`
  # and `mix nbpr.build` in sync.
  defp resolve_build_opts(pkg, app) do
    user = Application.get_env(app, :build_opts, [])

    case NimbleOptions.validate(user, pkg.build_opts) do
      {:ok, resolved} -> resolved
      {:error, %{message: msg}} -> Mix.raise("invalid build_opts for #{app}: #{msg}")
    end
  end

  defp install_target!(cache_dir, app) do
    target_src = Path.join(cache_dir, "target")

    if File.dir?(target_src) do
      priv_dest = priv_dir_for(app)
      # Wipe + recreate priv each run so a re-fetch never has to overwrite
      # read-only files left behind by the previous run (Buildroot ships
      # static archives like `libe2p.a` with mode 0444, which
      # `File.cp_r!/2` can't write over).
      File.rm_rf!(priv_dest)
      File.mkdir_p!(priv_dest)
      File.cp_r!(target_src, priv_dest)
    end
  end

  @doc false
  # Every artefact carries a `staging/` slice; installing it for every package
  # lets a NIF link any library an nbpr package ships, without the package
  # having had to anticipate it.
  @spec install_staging!(Path.t(), Path.t()) :: :ok
  def install_staging!(cache_dir, dest) do
    staging_src = Path.join(cache_dir, "staging")
    File.rm_rf!(dest)

    if File.dir?(staging_src) do
      File.mkdir_p!(dest)
      File.cp_r!(staging_src, dest)
    end

    :ok
  end

  defp install_rootfs!(cache_dir) do
    rootfs_src = Path.join(cache_dir, "rootfs")

    if File.dir?(rootfs_src) do
      overlay_dest = build_rootfs_overlay_dir()
      File.mkdir_p!(overlay_dest)
      File.cp_r!(rootfs_src, overlay_dest)
    end
  end
end
