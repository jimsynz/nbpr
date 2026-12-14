defmodule NBPR.Artifact.RootfsCheckTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  alias NBPR.Artifact.RootfsCheck

  describe "collisions/2" do
    test "is empty when packages route disjoint paths", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{"usr/lib/liba.so.1" => "a"})
      b = rootfs!(tmp_dir, "b", %{"lib/firmware/b.bin" => "b"})

      assert RootfsCheck.collisions([nbpr_a: a, nbpr_b: b], MapSet.new()) == []
    end

    test "reports a path two packages route with different contents", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{"usr/lib/libprotobuf-lite.so.32" => "v4"})
      b = rootfs!(tmp_dir, "b", %{"usr/lib/libprotobuf-lite.so.32" => "v5"})

      assert RootfsCheck.collisions([nbpr_b: b, nbpr_a: a], MapSet.new()) ==
               [{"usr/lib/libprotobuf-lite.so.32", [:nbpr_a, :nbpr_b]}]
    end

    test "allows a path two packages route with identical contents", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{"usr/share/LICENSE" => "same"})
      b = rootfs!(tmp_dir, "b", %{"usr/share/LICENSE" => "same"})

      assert RootfsCheck.collisions([nbpr_a: a, nbpr_b: b], MapSet.new()) == []
    end

    test "compares symlinks by target, without following them", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{})
      b = rootfs!(tmp_dir, "b", %{})
      c = rootfs!(tmp_dir, "c", %{})
      File.ln_s!("libfoo.so.1", Path.join(a, "libfoo.so"))
      File.ln_s!("libfoo.so.1", Path.join(b, "libfoo.so"))
      File.ln_s!("libfoo.so.2", Path.join(c, "libfoo.so"))

      assert RootfsCheck.collisions([nbpr_a: a, nbpr_b: b], MapSet.new()) == []

      assert RootfsCheck.collisions([nbpr_a: a, nbpr_c: c], MapSet.new()) ==
               [{"libfoo.so", [:nbpr_a, :nbpr_c]}]
    end

    test "reports any path the system's rootfs already has", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{"usr/lib/libz.so.1" => "z", "usr/lib/liba.so.1" => "a"})

      assert RootfsCheck.collisions([nbpr_a: a], MapSet.new(["usr/lib/libz.so.1"])) ==
               [{"usr/lib/libz.so.1", [:nbpr_a, :system]}]
    end

    test "reports a file one package ships where another needs a directory", %{
      tmp_dir: tmp_dir
    } do
      a = rootfs!(tmp_dir, "a", %{"usr/lib/foo" => "file"})
      b = rootfs!(tmp_dir, "b", %{"usr/lib/foo/bar" => "nested"})

      assert RootfsCheck.collisions([nbpr_a: a, nbpr_b: b], MapSet.new()) ==
               [{"usr/lib/foo", [:nbpr_a, :nbpr_b]}]
    end

    test "reports a path under something the system ships as a file or symlink", %{
      tmp_dir: tmp_dir
    } do
      a = rootfs!(tmp_dir, "a", %{"lib64/libfoo.so.1" => "foo"})

      assert RootfsCheck.collisions([nbpr_a: a], MapSet.new(["lib64", "lib/libc.so.6"])) ==
               [{"lib64", [:nbpr_a, :system]}]
    end

    test "reports a file where the system has a directory", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{})
      File.mkdir_p!(Path.join(a, "usr"))
      File.ln_s!("/opt/lib", Path.join(a, "usr/lib"))

      assert RootfsCheck.collisions([nbpr_a: a], MapSet.new(["usr/lib/libz.so.1"])) ==
               [{"usr/lib", [:nbpr_a, :system]}]
    end

    test "allows routing into directories the system already has", %{tmp_dir: tmp_dir} do
      a = rootfs!(tmp_dir, "a", %{"usr/lib/liba.so.1" => "a"})

      assert RootfsCheck.collisions([nbpr_a: a], MapSet.new(["usr/lib/libz.so.1"])) == []
    end

    test "ignores a package whose rootfs dir doesn't exist", %{tmp_dir: tmp_dir} do
      assert RootfsCheck.collisions([nbpr_a: Path.join(tmp_dir, "absent")], MapSet.new()) == []
    end
  end

  describe "parse_listing/1" do
    test "keeps paths under squashfs-root/, relative to the image root" do
      listing = """
      squashfs-root/bin/busybox
      squashfs-root/usr/lib/libz.so.1
      Parallel unsquashfs: Using 8 processors
      """

      assert RootfsCheck.parse_listing(listing) ==
               MapSet.new(["bin/busybox", "usr/lib/libz.so.1"])
    end
  end

  describe "system_files/1" do
    test "reports a missing image" do
      assert {:error, _} = RootfsCheck.system_files(nil)
      assert {:error, _} = RootfsCheck.system_files("/nonexistent/rootfs.squashfs")
    end

    test "lists a real squashfs image's files and symlinks", %{tmp_dir: tmp_dir} do
      if System.find_executable("mksquashfs") && System.find_executable("unsquashfs") do
        root = rootfs!(tmp_dir, "root", %{"usr/lib/libz.so.1" => "z", "etc/hostname" => "h"})
        File.ln_s!("libz.so.1", Path.join(root, "usr/lib/libz.so"))
        image = Path.join(tmp_dir, "rootfs.squashfs")
        {_, 0} = System.cmd("mksquashfs", [root, image, "-noappend", "-quiet"])

        assert RootfsCheck.system_files(image) ==
                 {:ok, MapSet.new(["etc/hostname", "usr/lib/libz.so", "usr/lib/libz.so.1"])}
      end
    end
  end

  defp rootfs!(tmp_dir, name, files) do
    root = Path.join(tmp_dir, name)
    File.mkdir_p!(root)

    for {rel, contents} <- files do
      path = Path.join(root, rel)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, contents)
    end

    root
  end
end
