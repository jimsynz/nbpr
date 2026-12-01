defmodule NBPR.Buildroot.Harvest do
  @moduledoc """
  Locates per-package Buildroot output and packages it as an
  `NBPR.Pack.sources()` map for hand-off to `NBPR.Pack.pack!/3`.

  After `NBPR.Buildroot.Builder.build!/3` runs `make <pkg>-rebuild` with
  `BR2_PER_PACKAGE_DIRECTORIES=y`, the per-package output is at:

      <output_dir>/per-package/<br_package>/
        ├── target/        # files installed into the rootfs
        ├── staging/       # sysroot-side (headers, .so symlinks for NIFs)
        └── host/          # build-host artefacts (skipped — not for distribution)

  Harvest returns the appropriate `:target` and `:staging` source paths
  if they exist; source-tarball collection is not yet automated.

  A package that builds several Buildroot packages (`br_packages:`), or routes
  part of its target tree to the rootfs (`rootfs_paths:`), goes through
  `merge_into!/2` and `route_rootfs!/2` on the way to `NBPR.Pack`.
  """

  @doc """
  Returns the `NBPR.Pack.sources()` map for `br_package` under `output_dir`.

  Raises if the per-package output directory is missing or empty — usually
  a sign that `BR2_PER_PACKAGE_DIRECTORIES=y` wasn't enabled or the build
  itself didn't run.
  """
  @spec harvest!(Path.t(), String.t()) :: NBPR.Pack.sources()
  def harvest!(output_dir, br_package)
      when is_binary(output_dir) and is_binary(br_package) do
    pp_dir = Path.join([output_dir, "per-package", br_package])

    unless File.dir?(pp_dir) do
      raise """
      no per-package output found at #{pp_dir}.

      Likely causes:
        - The build never ran (`make #{br_package}-rebuild` failed silently)
        - `BR2_PER_PACKAGE_DIRECTORIES=y` is not set in the defconfig
      """
    end

    sources =
      %{}
      |> maybe_add(:target, Path.join(pp_dir, "target"))
      |> maybe_add(:staging, Path.join(pp_dir, "staging"))
      |> maybe_add(:legal_info, Path.join(pp_dir, "legal-info"))

    if map_size(sources) == 0 do
      raise "per-package output for #{br_package} contains neither target/ nor staging/"
    end

    sources
  end

  @doc """
  Overlays one harvest's `sources` onto the tree at `root`
  (`root/{target,staging,legal-info}`), creating it as needed. Symlinks are
  copied as symlinks.

  Called once per Buildroot package, straight after its build: the Shell
  backend clears its extract dir at the start of every build, so a harvest
  doesn't survive the next package's.
  """
  @spec merge_into!(NBPR.Pack.sources(), Path.t()) :: :ok
  def merge_into!(sources, root) when is_map(sources) and is_binary(root) do
    Enum.each(sources, fn {key, src} ->
      dest = Path.join(root, dir_name(key))
      File.mkdir_p!(dest)
      File.cp_r!(src, dest)
    end)
  end

  @doc """
  Moves each of `rootfs_paths` out of `root/target` into `root/rootfs`, and
  returns the `NBPR.Pack.sources()` map for whatever `root` now holds.

  `target/` installs into the package's `priv`; `rootfs/` installs into the
  firmware's rootfs overlay. A path the target tree doesn't have is skipped,
  so a package can route `lib/firmware` without every build shipping some.
  """
  @spec route_rootfs!(Path.t(), [String.t()]) :: NBPR.Pack.sources()
  def route_rootfs!(root, rootfs_paths) when is_binary(root) and is_list(rootfs_paths) do
    target = Path.join(root, "target")
    rootfs = Path.join(root, "rootfs")

    Enum.each(rootfs_paths, fn rel ->
      from = Path.join(target, rel)

      if File.exists?(from) do
        # Copy-then-remove rather than rename, so two entries where one sits
        # inside the other (`usr/lib/foo`, then `usr/lib`) merge.
        to = Path.join(rootfs, rel)
        File.mkdir_p!(Path.dirname(to))
        File.cp_r!(from, to)
        File.rm_rf!(from)
      end
    end)

    Map.new(
      for key <- [:target, :staging, :rootfs, :legal_info],
          path = Path.join(root, dir_name(key)),
          File.dir?(path),
          do: {key, path}
    )
  end

  defp dir_name(:target), do: "target"
  defp dir_name(:staging), do: "staging"
  defp dir_name(:rootfs), do: "rootfs"
  defp dir_name(:legal_info), do: "legal-info"

  defp maybe_add(map, key, path) do
    if File.dir?(path), do: Map.put(map, key, path), else: map
  end
end
