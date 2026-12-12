defmodule NBPR.Buildroot.BuilderTest do
  use ExUnit.Case, async: true

  alias NBPR.Buildroot.Builder

  describe "stable_output_dir/3" do
    test "isolates system releases sharing the same Buildroot version" do
      old = Builder.stable_output_dir(:nerves_system_rpi3, "2.2.4", "2026.08.2")
      new = Builder.stable_output_dir(:nerves_system_rpi3, "2.2.5", "2026.08.2")

      refute old == new
      assert Path.basename(new) == "nerves_system_rpi3-2.2.5-2026.08.2"
      assert new == Builder.stable_output_dir(:nerves_system_rpi3, "2.2.5", "2026.08.2")

      # Neither release may reuse the legacy, unversioned build tree.
      legacy = Path.join(Path.dirname(new), "nerves_system_rpi3-2026.08.2")
      refute old == legacy
      refute new == legacy
    end

    test "isolates systems and Buildroot versions" do
      paths = [
        Builder.stable_output_dir(:nerves_system_rpi3, "2.2.5", "2026.08.2"),
        Builder.stable_output_dir(:nerves_system_rpi4, "2.2.5", "2026.08.2"),
        Builder.stable_output_dir(:nerves_system_rpi3, "2.2.5", "2026.08.3")
      ]

      assert length(Enum.uniq(paths)) == 3
    end

    test "container volumes inherit system release isolation" do
      volumes =
        for version <- ["2.2.4", "2.2.5"] do
          :nerves_system_rpi3
          |> Builder.stable_output_dir(version, "2026.08.2")
          |> Path.basename()
          |> NBPR.Buildroot.Backend.Container.volume_name()
        end

      assert volumes == [
               "nbpr_build_nerves_system_rpi3-2_2_4-2026_08_2",
               "nbpr_build_nerves_system_rpi3-2_2_5-2026_08_2"
             ]

      refute "nbpr_build_nerves_system_rpi3-2026_08_2" in volumes
    end
  end

  describe "libc_of_system/1" do
    test "reads musl from the system's toolchain kconfig" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y\n")

      assert Builder.libc_of_system(system) == :musl
    end

    test "reads glibc as :gnu" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_GLIBC=y\n")

      assert Builder.libc_of_system(system) == :gnu
    end

    test "a commented-out musl line is not a musl system" do
      system = system_with!("# BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y is not set\n")

      assert Builder.libc_of_system(system) == :gnu
    end

    test "a toolchain URL mentioning musl doesn't override the kconfig" do
      # The x86_64 system names its toolchain `..._nerves_linux_musl`, but
      # kconfig is what decides what the package compiles against — so the
      # marker is the one being read, not the URL.
      system =
        system_with!("""
        BR2_TOOLCHAIN_EXTERNAL_URL="https://example.test/nerves_toolchain_x86_64_nerves_linux_musl.tar.xz"
        BR2_TOOLCHAIN_EXTERNAL_CUSTOM_GLIBC=y
        """)

      assert Builder.libc_of_system(system) == :gnu
    end

    test "assumes glibc when there's no defconfig to read" do
      assert Builder.libc_of_system(tmp_dir!()) == :gnu
    end
  end

  describe "ensure_libc_supported!/3" do
    test "raises for a package that declares the system's libc unsupported" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y\n")

      assert_raise Mix.Error, ~r/cannot be built against musl/, fn ->
        Builder.ensure_libc_supported!(package(unsupported_libc: [:musl]), system, :x86_64)
      end
    end

    test "the message names the system and points at the package's docs" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y\n")

      error =
        assert_raise Mix.Error, fn ->
          Builder.ensure_libc_supported!(package(unsupported_libc: [:musl]), system, :x86_64)
        end

      assert error.message =~ "x86_64 uses musl"
      assert error.message =~ "NBPR.Test"
    end

    test "passes on a libc the package doesn't exclude" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_GLIBC=y\n")

      assert Builder.ensure_libc_supported!(package(unsupported_libc: [:musl]), system, :rpi4) ==
               :ok
    end

    test "passes for a package that excludes nothing" do
      system = system_with!("BR2_TOOLCHAIN_EXTERNAL_CUSTOM_MUSL=y\n")

      assert Builder.ensure_libc_supported!(package(unsupported_libc: []), system, :x86_64) == :ok
    end
  end

  defp package(opts) do
    %NBPR.Package{
      name: :test,
      version: 1,
      module: NBPR.Test,
      description: "test",
      br_package: "test",
      build_opts: [],
      build_opt_extensions: %{},
      daemons: [],
      kernel_modules: [],
      runtime_env: [],
      unsupported_libc: Keyword.fetch!(opts, :unsupported_libc),
      artifact_sites: []
    }
  end

  defp system_with!(defconfig) do
    dir = tmp_dir!()
    File.write!(Path.join(dir, "nerves_defconfig"), defconfig)
    dir
  end

  defp tmp_dir! do
    dir = Path.join(System.tmp_dir!(), "nbpr-builder-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end
end
