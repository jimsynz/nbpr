defmodule NBPR.Buildroot.Backend.Shell do
  @moduledoc """
  Buildroot backend that runs `make` natively on the host.

  Only usable inside the Nerves canonical build env (`mix nerves.system.shell`
  or the `nerves_system_br` container), detected by `in_canonical_env?/0`.
  There the toolchain wrappers, sysroot paths, and ABI flags already match the
  canonical build, so no container is needed — and nesting one would be
  redundant.

  Unlike the container backends, extraction happens on the host in Elixir
  (`NBPR.Buildroot.FilesList.copy!/4`) because the build dir is a plain
  directory the host can read directly.
  """

  @behaviour NBPR.Buildroot.Backend

  alias NBPR.Buildroot.{Build, FilesList, Finalize}

  @impl true
  def available?, do: in_canonical_env?()

  @impl true
  def build!(spec) do
    ensure_linux!()

    output_dir = spec.output_dir
    File.mkdir_p!(output_dir)
    File.write!(Path.join(output_dir, ".config"), spec.defconfig_text)

    run_make!(spec.br_source, output_dir, spec.env, ["olddefconfig"])

    # `<pkg>-dirclean && <pkg>` (not `<pkg>-rebuild`) so BR snapshots the
    # before/after target trees and writes a populated `.files-list*.txt`.
    # See NBPR.Buildroot.FilesList for the rationale.
    run_make!(spec.br_source, output_dir, spec.env, ["#{spec.br_package}-dirclean"])
    run_make!(spec.br_source, output_dir, spec.env, [spec.br_package])

    # Best-effort: packages without `FOO_LICENSE_FILES` declared get no output.
    _ =
      try do
        run_make!(spec.br_source, output_dir, spec.env, ["#{spec.br_package}-legal-info"])
      rescue
        _ -> :ok
      end

    extract_dir = output_dir <> ".extract"
    File.rm_rf!(extract_dir)
    {build_dir, basename} = package_dirs!(spec)
    pp_src = Path.join([output_dir, "per-package", spec.br_package])
    pp_dst = Path.join([extract_dir, "per-package", spec.br_package])

    FilesList.copy!(
      Path.join(pp_src, "target"),
      Path.join(pp_dst, "target"),
      Path.join(build_dir, ".files-list.txt")
    )

    FilesList.copy!(
      staging_src(pp_src),
      Path.join(pp_dst, "staging"),
      Path.join(build_dir, ".files-list-staging.txt"),
      keep_dev: true
    )

    finalize!(Path.join(pp_dst, "target"), Path.join(pp_src, "host/bin"), output_dir)

    collect_legal_info!(output_dir, spec.br_package, basename, pp_dst)

    extract_dir
  end

  # Buildroot's `target-finalize` never runs on this path (see
  # NBPR.Buildroot.Finalize), so apply its cleanup and stripping to the
  # harvested target tree here.
  defp finalize!(target_dir, host_bin_dir, output_dir) do
    script = Finalize.script(target_dir, host_bin_dir, Path.join(output_dir, ".config"))

    # `-e` so an unexpected failure aborts rather than silently shipping an
    # unfinalized artefact. No `pipefail`: `sh` is dash on Debian-family hosts,
    # which doesn't have it, and the fragment guards its own pipelines.
    case System.cmd("sh", ["-e", "-c", script], stderr_to_stdout: true) do
      {output, 0} ->
        if output != "", do: Mix.shell().info(output)
        :ok

      {output, status} ->
        raise "Buildroot target-finalize equivalent failed (exit #{status}): #{output}"
    end
  end

  @doc """
  Returns `true` when we're already running inside a Nerves canonical build env
  (so a container backend would be redundant).

  Detection: `IN_NERVES_DEV_SHELL=1` env var, or `/home/nerves/project` exists
  on disk (the standard working dir in nerves_system_br images).
  """
  @spec in_canonical_env?() :: boolean()
  def in_canonical_env? do
    System.get_env("IN_NERVES_DEV_SHELL") == "1" or File.dir?("/home/nerves/project")
  end

  defp collect_legal_info!(output_dir, br_package, basename, pp_dst) do
    licenses_dir = Path.join([output_dir, "legal-info", "licenses", basename])

    with true <- basename != "" and File.dir?(licenses_dir),
         license_files = list_files(licenses_dir),
         [_ | _] <- license_files do
      legal_info_dir = Path.join(pp_dst, "legal-info")
      File.mkdir_p!(legal_info_dir)
      out_path = Path.join(legal_info_dir, "#{br_package}.txt")
      contents = license_files |> Enum.map(&File.read!/1) |> Enum.join("\n\n\n")
      File.write!(out_path, contents)
    else
      _ -> :ok
    end
  end

  defp list_files(dir) do
    dir
    |> Path.join("**")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.sort()
  end

  # Locates the per-package STAGING_DIR. With a Nerves (external) toolchain,
  # `STAGING_DIR` is the toolchain sysroot at `<pp>/host/<tuple>/sysroot`, not a
  # separate `<pp>/staging` dir — that's where `.files-list-staging.txt` paths
  # are rooted. Falls back to `<pp>/staging` for an internal toolchain.
  defp staging_src(pp_src) do
    case Path.wildcard(Path.join(pp_src, "host/*/sysroot")) do
      [dir | _] -> dir
      [] -> Path.join(pp_src, "staging")
    end
  end

  defp ensure_linux! do
    case :os.type() do
      {:unix, :linux} ->
        :ok

      other ->
        raise """
        Buildroot build currently requires a Linux host; detected #{inspect(other)}.

        On other hosts the build runs in a container instead (docker/podman).
        For a native build, run `mix nbpr.build` on a Linux machine or inside
        `mix nerves.system.shell` (which gives you a Linux shell with BR already
        set up).
        """
    end
  end

  # Buildroot owns TARGET_ABI — it composes `$(TARGET_ABI)` into TARGET_CFLAGS
  # and derives the value from the defconfig. Nerves also exports TARGET_ABI to
  # the environment for the active target (e.g. "gnu" on rpi4), and `make`
  # imports environment variables as make variables — so an inherited TARGET_ABI
  # lands as a bare token in every target compile/link line (`ld: cannot find
  # gnu`). The container backend forwards only the explicit build env and never
  # sees it; unset it here so the native path matches.
  # Nerves' nerves_env.exs also exports the cross toolchain over the standard
  # build variables: AR, AS, CC, CXX, LD, STRIP, CFLAGS, CPPFLAGS, CXXFLAGS and
  # LDFLAGS. Buildroot's "Hide troublesome environment variables from sub
  # processes" block unexports AR, CC, CFLAGS, CXX, CXXFLAGS and LD, so those
  # never reach a package. It does not unexport AS, STRIP, CPPFLAGS or LDFLAGS,
  # and a host package then builds against the target toolchain and sysroot.
  #
  # STRIP is the one that fails outright rather than silently: meson reads it
  # from the environment and strips what it installs, so `host-libglib2` ran
  # `<tuple>-strip` over its own x86-64 `libglib-2.0.so` and got "Unable to
  # recognise the architecture of the input file".
  #
  # System.cmd's :env merges with the caller's environment, so explicitly unset
  # each one for every make invocation.
  @scrubbed_env [
    {"AS", nil},
    {"CPPFLAGS", nil},
    {"LDFLAGS", nil},
    {"STRIP", nil},
    {"TARGET_ABI", nil}
  ]

  defp run_make!(cwd, output_dir, env, targets) do
    args = Build.make_args(output_dir, targets)
    cmd = "make #{Enum.join(args, " ")}"
    Mix.shell().info("[nbpr] running: #{cmd}")

    case System.cmd("make", args,
           cd: cwd,
           env: env ++ @scrubbed_env,
           into: IO.stream(:stdio, :line),
           stderr_to_stdout: true
         ) do
      {_, 0} ->
        :ok

      {_, status} ->
        raise "Buildroot `#{cmd}` failed with exit status #{status}"
    end
  end

  # The exact build dir and licence-dir name, from Buildroot itself. See
  # `NBPR.Buildroot.Build.dir_vars/1` for why this isn't a glob.
  defp package_dirs!(spec) do
    {dir_var, basename_var} = Build.dir_vars(spec.br_package)

    args =
      Build.make_args(spec.output_dir, ["-s", "printvars", "VARS=#{dir_var} #{basename_var}"])

    vars =
      case System.cmd("make", args, cd: spec.br_source, env: spec.env ++ @scrubbed_env) do
        {output, 0} -> Build.parse_printvars(output)
        {output, status} -> raise "Buildroot `make printvars` failed (exit #{status}): #{output}"
      end

    build_dir = Map.get(vars, dir_var)

    unless is_binary(build_dir) and File.dir?(build_dir) do
      raise "Buildroot reports no build dir for #{spec.br_package} " <>
              "(#{dir_var}=#{inspect(build_dir)})"
    end

    {build_dir, Map.get(vars, basename_var, "")}
  end
end
