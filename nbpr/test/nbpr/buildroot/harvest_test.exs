defmodule NBPR.Buildroot.HarvestTest do
  use ExUnit.Case, async: true

  alias NBPR.Buildroot.Harvest

  setup do
    tmp = Path.join(System.tmp_dir!(), "nbpr_harvest_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    {:ok, tmp: tmp}
  end

  describe "harvest!/2" do
    test "returns target and staging paths when present", %{tmp: tmp} do
      pp = Path.join([tmp, "per-package", "jq"])
      File.mkdir_p!(Path.join([pp, "target", "usr", "bin"]))
      File.mkdir_p!(Path.join([pp, "staging", "usr", "include"]))
      File.write!(Path.join([pp, "target", "usr", "bin", "jq"]), "stub")

      sources = Harvest.harvest!(tmp, "jq")

      assert sources[:target] == Path.join(pp, "target")
      assert sources[:staging] == Path.join(pp, "staging")
    end

    test "returns only target when staging is absent", %{tmp: tmp} do
      pp = Path.join([tmp, "per-package", "jq"])
      File.mkdir_p!(Path.join([pp, "target", "usr", "bin"]))

      sources = Harvest.harvest!(tmp, "jq")

      assert Map.has_key?(sources, :target)
      refute Map.has_key?(sources, :staging)
    end

    test "raises when per-package output dir is missing", %{tmp: tmp} do
      assert_raise RuntimeError, ~r/no per-package output found/, fn ->
        Harvest.harvest!(tmp, "jq")
      end
    end

    test "raises when per-package dir exists but has neither target nor staging", %{tmp: tmp} do
      pp = Path.join([tmp, "per-package", "jq"])
      File.mkdir_p!(pp)

      assert_raise RuntimeError, ~r/contains neither target.*nor staging/, fn ->
        Harvest.harvest!(tmp, "jq")
      end
    end
  end

  describe "merge_into!/2" do
    test "overlays several harvests onto one tree, keeping symlinks", %{tmp: tmp} do
      runtime = Path.join(tmp, "runtime")
      driver = Path.join(tmp, "driver")
      write!(Path.join(runtime, "target/usr/lib/libhailort.so.5.3.0"), "lib")
      File.ln_s!("libhailort.so.5.3.0", Path.join(runtime, "target/usr/lib/libhailort.so.5"))
      write!(Path.join(runtime, "staging/usr/include/hailo/hailort.h"), "h")
      write!(Path.join(runtime, "legal-info/hailort.txt"), "MIT")
      write!(Path.join(driver, "target/lib/modules/6.12.0/extra/hailo1x_pci.ko"), "ko")
      write!(Path.join(driver, "legal-info/hailort-drivers.txt"), "GPL-2.0")

      merged = Path.join(tmp, "merged")

      :ok =
        Harvest.merge_into!(
          %{
            target: Path.join(runtime, "target"),
            staging: Path.join(runtime, "staging"),
            legal_info: Path.join(runtime, "legal-info")
          },
          merged
        )

      :ok =
        Harvest.merge_into!(
          %{target: Path.join(driver, "target"), legal_info: Path.join(driver, "legal-info")},
          merged
        )

      assert File.regular?(Path.join(merged, "target/usr/lib/libhailort.so.5.3.0"))
      assert {:ok, _} = File.read_link(Path.join(merged, "target/usr/lib/libhailort.so.5"))
      assert File.regular?(Path.join(merged, "target/lib/modules/6.12.0/extra/hailo1x_pci.ko"))
      assert File.regular?(Path.join(merged, "staging/usr/include/hailo/hailort.h"))

      assert File.ls!(Path.join(merged, "legal-info")) |> Enum.sort() ==
               ["hailort-drivers.txt", "hailort.txt"]
    end
  end

  describe "route_rootfs!/2" do
    test "moves the listed subtrees from target to rootfs and keeps the rest in target", %{
      tmp: tmp
    } do
      write!(Path.join(tmp, "target/lib/firmware/hailo/hailo10h/scu_fw.bin"), "fw")
      write!(Path.join(tmp, "target/usr/lib/libhailort.so.5.3.0"), "lib")
      write!(Path.join(tmp, "target/lib/modules/6.12.0/extra/hailo1x_pci.ko"), "ko")
      write!(Path.join(tmp, "legal-info/hailort.txt"), "MIT")

      sources = Harvest.route_rootfs!(tmp, ["lib/firmware", "usr/lib"])

      assert sources == %{
               target: Path.join(tmp, "target"),
               rootfs: Path.join(tmp, "rootfs"),
               legal_info: Path.join(tmp, "legal-info")
             }

      assert File.regular?(Path.join(tmp, "rootfs/lib/firmware/hailo/hailo10h/scu_fw.bin"))
      assert File.regular?(Path.join(tmp, "rootfs/usr/lib/libhailort.so.5.3.0"))
      refute File.exists?(Path.join(tmp, "target/lib/firmware"))
      refute File.exists?(Path.join(tmp, "target/usr/lib"))
      assert File.regular?(Path.join(tmp, "target/lib/modules/6.12.0/extra/hailo1x_pci.ko"))
    end

    test "skips a path the target tree doesn't have", %{tmp: tmp} do
      write!(Path.join(tmp, "target/usr/bin/tool"), "bin")

      assert Harvest.route_rootfs!(tmp, ["lib/firmware"]) == %{target: Path.join(tmp, "target")}
    end

    test "merges an entry nested inside another one routed after it", %{tmp: tmp} do
      write!(Path.join(tmp, "target/usr/lib/foo/plugin.so"), "p")
      write!(Path.join(tmp, "target/usr/lib/libbar.so"), "b")

      Harvest.route_rootfs!(tmp, ["usr/lib/foo", "usr/lib"])

      assert File.regular?(Path.join(tmp, "rootfs/usr/lib/foo/plugin.so"))
      assert File.regular?(Path.join(tmp, "rootfs/usr/lib/libbar.so"))
    end
  end

  defp write!(path, contents) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end
end
