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
  """

  @system_prefix "squashfs-root/"

  @doc """
  Returns `[{relative_path, owners}]`, sorted by path, for every colliding
  path. `owners` lists the apps routing the path, sorted, followed by
  `:system` when the system's rootfs has it too.

  `packages` is a list of `{app, rootfs_dir}`; `system_files` is the set of
  relative paths in the system's rootfs (see `system_files/1`).
  """
  @spec collisions([{atom(), Path.t()}], MapSet.t()) :: [{String.t(), [atom()]}]
  def collisions(packages, system_files) do
    packages
    |> Enum.flat_map(fn {app, root} -> for rel <- files(root), do: {rel, {app, root}} end)
    |> Enum.group_by(fn {rel, _owner} -> rel end, fn {_rel, owner} -> owner end)
    |> Enum.flat_map(fn {rel, owners} -> collision(rel, owners, system_files) end)
    |> Enum.sort()
  end

  @doc """
  Lists the non-directory paths in the squashfs image at `squashfs`, relative
  to its root, with `unsquashfs`.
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

  defp collision(rel, owners, system_files) do
    apps = owners |> Enum.map(fn {app, _root} -> app end) |> Enum.sort()

    cond do
      MapSet.member?(system_files, rel) -> [{rel, apps ++ [:system]}]
      length(owners) > 1 and not identical?(rel, owners) -> [{rel, apps}]
      true -> []
    end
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
