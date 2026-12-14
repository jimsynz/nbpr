defmodule NBPR.Artifact.RootfsCheck do
  @moduledoc """
  Fetch-time check that the files nbpr packages route to the rootfs overlay
  don't collide.

  Every package's `rootfs/` is copied into one overlay, and the overlay is laid
  over the system's own rootfs when the firmware is assembled. A path claimed
  twice ships whichever copy lands last, so `mix nbpr.fetch` refuses:

    * **two packages routing the same path with different contents.**
      Byte-identical copies are allowed, since the same bytes ship whichever
      wins.
    * **a package routing a path the system's rootfs already has.** Telling
      whether the two match would mean extracting the system's copy from its
      squashfs, so every such path counts.

  A file or symlink where another side needs a directory counts as a collision
  too.
  """

  @system_prefix "squashfs-root/"

  @doc """
  Returns `[{relative_path, owners}]`, sorted by path, for every colliding
  path. `owners` lists the apps involved, sorted, followed by `:system` when
  the system's rootfs is involved too.

  Besides two sides shipping the same path, a path one side ships as a file
  (or symlink) where another needs a directory collides too: the overlay
  copy fails on it, or writes through the symlink.

  `packages` is a list of `{app, rootfs_dir}`; `system_files` is the set of
  relative paths in the system's rootfs (see `system_files/1`).
  """
  @spec collisions([{atom(), Path.t()}], MapSet.t()) :: [{String.t(), [atom()]}]
  def collisions(packages, system_files) do
    leaves = for {app, root} <- packages, rel <- files(root), do: {rel, {app, root}}
    by_path = Enum.group_by(leaves, fn {rel, _owner} -> rel end, fn {_rel, owner} -> owner end)
    system_dirs = for file <- system_files, dir <- ancestors(file), into: MapSet.new(), do: dir

    same_path =
      Enum.flat_map(by_path, fn {rel, owners} ->
        same_path_collision(rel, owners, system_files, system_dirs)
      end)

    nested =
      for {rel, {app, _root}} <- leaves,
          dir <- ancestors(rel),
          collision <- nested_collision(dir, app, by_path, system_files),
          do: collision

    (same_path ++ nested)
    |> Enum.group_by(fn {path, _apps, _system?} -> path end)
    |> Enum.map(fn {path, entries} -> {path, owners(entries)} end)
    |> Enum.sort()
  end

  @doc """
  Lists the paths of files, symlinks and empty directories in the squashfs
  image at `squashfs`, relative to its root, with `unsquashfs -lc`.
  """
  @spec system_files(Path.t() | nil) :: {:ok, MapSet.t()} | {:error, String.t()}
  def system_files(squashfs) do
    cond do
      is_nil(squashfs) or not File.regular?(squashfs) ->
        {:error, "the system's rootfs.squashfs wasn't found"}

      is_nil(System.find_executable("unsquashfs")) ->
        {:error, "unsquashfs not found"}

      true ->
        case System.cmd("unsquashfs", ["-n", "-lc", squashfs]) do
          {listing, 0} -> {:ok, parse_listing(listing)}
          {_, status} -> {:error, "unsquashfs failed with exit status #{status}"}
        end
    end
  end

  @doc """
  Parses `unsquashfs -lc` output into a set of paths relative to the image
  root.
  """
  @spec parse_listing(String.t()) :: MapSet.t()
  def parse_listing(listing) do
    for line <- String.split(listing, "\n", trim: true),
        String.starts_with?(line, @system_prefix),
        into: MapSet.new(),
        do: String.replace_prefix(line, @system_prefix, "")
  end

  defp same_path_collision(rel, owners, system_files, system_dirs) do
    apps = Enum.map(owners, fn {app, _root} -> app end)

    cond do
      MapSet.member?(system_files, rel) or MapSet.member?(system_dirs, rel) ->
        [{rel, apps, true}]

      length(owners) > 1 and not identical?(rel, owners) ->
        [{rel, apps, false}]

      true ->
        []
    end
  end

  # `app` needs `dir` to be a directory; anyone shipping it as a leaf clashes.
  defp nested_collision(dir, app, by_path, system_files) do
    system? = MapSet.member?(system_files, dir)
    others = by_path |> Map.get(dir, []) |> Enum.map(fn {other, _root} -> other end)

    if system? or others != [], do: [{dir, [app | others], system?}], else: []
  end

  defp owners(entries) do
    apps = entries |> Enum.flat_map(fn {_path, apps, _system?} -> apps end) |> Enum.uniq()
    system = if Enum.any?(entries, fn {_path, _apps, system?} -> system? end), do: [:system]

    Enum.sort(apps) ++ List.wrap(system)
  end

  defp ancestors(rel) do
    rel
    |> Path.split()
    |> Enum.drop(-1)
    |> Enum.scan(&Path.join(&2, &1))
  end

  defp identical?(rel, owners) do
    owners
    |> Enum.map(fn {_app, root} -> contents(Path.join(root, rel)) end)
    |> Enum.uniq()
    |> length() == 1
  end

  defp contents(path) do
    case File.read_link(path) do
      {:ok, target} -> {:symlink, target}
      {:error, _} -> {:file, File.read!(path)}
    end
  end

  # Symlinks are listed, not followed: a symlink is itself what gets shipped.
  defp files(root) do
    if File.dir?(root), do: walk(root, ""), else: []
  end

  defp walk(root, rel) do
    for entry <- File.ls!(Path.join(root, rel)),
        path = if(rel == "", do: entry, else: Path.join(rel, entry)),
        file <- entry_files(root, path),
        do: file
  end

  defp entry_files(root, path) do
    case File.lstat!(Path.join(root, path)) do
      %File.Stat{type: :directory} -> walk(root, path)
      _ -> [path]
    end
  end
end
