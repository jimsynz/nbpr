defmodule Mix.Tasks.Nbpr.FetchTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Nbpr.Fetch

  describe "derive_module/1" do
    test "maps an app name to the NBPR.<Camel> module" do
      assert Fetch.derive_module(:nbpr_jq) == NBPR.Jq
      assert Fetch.derive_module("nbpr_jq") == NBPR.Jq
      assert Fetch.derive_module(:nbpr_dnsmasq) == NBPR.Dnsmasq
      assert Fetch.derive_module(:nbpr_some_long_name) == NBPR.SomeLongName
    end
  end

  describe "priv_dir_for/1" do
    test "returns the build-path priv directory for the given app" do
      expected = Path.join([Mix.Project.build_path(), "lib", "nbpr_jq", "priv"])
      assert Fetch.priv_dir_for(:nbpr_jq) == expected
    end
  end

  describe "build_rootfs_overlay_dir/0" do
    test "returns the same path Mix.Tasks.Firmware uses for its build overlay" do
      expected = Path.join([Mix.Project.build_path(), "nerves", "rootfs_overlay"])
      assert Fetch.build_rootfs_overlay_dir() == expected
    end
  end

  describe "staging_dir_for/1" do
    test "sits under the build path, outside any priv, so it never ships" do
      assert Fetch.staging_dir_for(:nbpr_hailo10) ==
               Path.join([Mix.Project.build_path(), "nbpr", "staging", "nbpr_hailo10"])
    end
  end

  describe "install_staging!/2" do
    setup do
      tmp =
        Path.join(System.tmp_dir!(), "nbpr_fetch_staging_#{System.unique_integer([:positive])}")

      cache = Path.join(tmp, "cache")
      dest = Path.join(tmp, "staging/nbpr_hailo10")
      on_exit(fn -> File.rm_rf!(tmp) end)

      File.mkdir_p!(Path.join(cache, "staging/usr/include/hailo"))
      File.mkdir_p!(Path.join(cache, "staging/usr/lib"))
      File.write!(Path.join(cache, "staging/usr/include/hailo/hailort.h"), "/* header */")
      File.write!(Path.join(cache, "staging/usr/lib/libhailort.so.5.3.0"), "elf")
      File.ln_s!("libhailort.so.5.3.0", Path.join(cache, "staging/usr/lib/libhailort.so"))

      {:ok, cache: cache, dest: dest}
    end

    test "copies the artefact's staging, keeping dev symlinks", %{cache: cache, dest: dest} do
      :ok = Fetch.install_staging!(cache, dest)

      assert File.read!(Path.join(dest, "usr/include/hailo/hailort.h")) == "/* header */"

      assert {:ok, "libhailort.so.5.3.0"} =
               File.read_link(Path.join(dest, "usr/lib/libhailort.so"))
    end

    test "clears a previous run's staging when the artefact has none", %{
      cache: cache,
      dest: dest
    } do
      File.mkdir_p!(Path.join(dest, "usr/include"))
      File.write!(Path.join(dest, "usr/include/stale.h"), "")
      File.rm_rf!(Path.join(cache, "staging"))

      :ok = Fetch.install_staging!(cache, dest)
      refute File.exists?(dest)
    end
  end
end
