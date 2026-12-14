defmodule NBPR.Buildroot.Backend.BuildDirTest do
  # See `NBPR.Buildroot.Build.dir_vars/1` for why backends ask Buildroot
  # rather than glob. The fixture holds a stale `hailort-4.24.0` and
  # `hailort-drivers-*` next to `hailort-5.3.0`; a stub `make` on PATH answers
  # `printvars` the way Buildroot would.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias NBPR.Buildroot.Backend.{Container, Shell}

  setup do
    tmp = Path.join(System.tmp_dir!(), "nbpr_build_dir_#{System.unique_integer([:positive])}")
    out = Path.join(tmp, "out")
    br = Path.join(tmp, "br")
    bin = Path.join(tmp, "bin")
    File.mkdir_p!(br)
    File.mkdir_p!(bin)

    write!(
      Path.join(out, "build/hailort-5.3.0/.files-list.txt"),
      "hailort,./usr/lib/libhailort.so.5.3.0\n"
    )

    write!(
      Path.join(out, "build/hailort-4.24.0/.files-list.txt"),
      "hailort,./usr/lib/libhailort.so.4.24.0\n"
    )

    write!(
      Path.join(out, "build/hailort-drivers-5.3.0/.files-list.txt"),
      "hailort-drivers,./lib/modules/hailo1x_pci.ko\n"
    )

    target = Path.join(out, "per-package/hailort/target")
    write!(Path.join(target, "usr/lib/libhailort.so.5.3.0"), "v5")
    write!(Path.join(target, "usr/lib/libhailort.so.4.24.0"), "v4")
    write!(Path.join(target, "lib/modules/hailo1x_pci.ko"), "ko")

    write!(Path.join(out, "legal-info/licenses/hailort-5.3.0/LICENSE"), "MIT v5")
    write!(Path.join(out, "legal-info/licenses/hailort-4.24.0/LICENSE"), "MIT v4")
    write!(Path.join(out, "legal-info/licenses/hailort-drivers-5.3.0/LICENSE"), "GPL")

    make = Path.join(bin, "make")

    File.write!(make, """
    #!/bin/sh
    # Stub Buildroot: every target succeeds unless the output dir holds a
    # `.fail-<target>` marker; printvars answers for hailort. `<pkg>-legal-info`
    # fails without `legal-info/`, as Buildroot's `.warnings` redirect does.
    out=
    for arg in "$@"; do
      [ -e "$out/.fail-$arg" ] && { echo "make: *** [$arg] Error 1" >&2; exit 2; }
      case "$arg" in
        O=*) out="${arg#O=}" ;;
        printvars)
          printf 'HAILORT_BASENAME_RAW=hailort-5.3.0\\nHAILORT_DIR=%s/build/hailort-5.3.0\\n' "$out"
          exit 0 ;;
        *) if [ -e "$out/.fail-$arg" ]; then echo "make: *** [$arg] Error 1" >&2; exit 2; fi ;;
      esac
    done
    exit 0
    """)

    File.chmod!(make, 0o755)

    path = System.get_env("PATH")
    System.put_env("PATH", bin <> ":" <> path)

    on_exit(fn ->
      System.put_env("PATH", path)
      File.rm_rf!(tmp)
    end)

    {:ok, out: out, br: br}
  end

  test "Shell harvests the build dir Buildroot names", %{out: out, br: br} do
    extract = capture_io(fn -> send(self(), {:extract, Shell.build!(shell_spec(out, br))}) end)
    assert_received {:extract, extract_dir}, extract

    assert_harvested(Path.join(extract_dir, "per-package/hailort"))
  end

  test "the container script harvests the build dir Buildroot names", %{out: out, br: br} do
    extract_dir = out <> ".extract"
    defconfig = Path.join(extract_dir, "_nbpr_defconfig.in")
    write!(defconfig, "")

    script = Container.build_script(out, defconfig, br, "hailort", extract_dir, false)
    {output, status} = System.cmd("bash", ["-c", script], stderr_to_stdout: true)

    assert status == 0, output
    assert_harvested(Path.join(extract_dir, "per-package/hailort"))
  end

  describe "an output dir with no `legal-info/` yet" do
    setup %{out: out} do
      File.rm_rf!(Path.join(out, "legal-info"))
      :ok
    end

    test "still builds with Shell", %{out: out, br: br} do
      capture_io(fn -> Shell.build!(shell_spec(out, br)) end)
      assert File.dir?(Path.join(out, "legal-info"))
    end

    test "still builds with the container script", %{out: out, br: br} do
      extract_dir = out <> ".extract"
      defconfig = Path.join(extract_dir, "_nbpr_defconfig.in")
      write!(defconfig, "")

      script = Container.build_script(out, defconfig, br, "hailort", extract_dir, false)
      {output, status} = System.cmd("bash", ["-c", script], stderr_to_stdout: true)

      assert status == 0, output
    end
  end

  describe "a failing `<pkg>-legal-info`" do
    setup %{out: out} do
      File.write!(Path.join(out, ".fail-hailort-legal-info"), "")
    end

    test "fails the Shell build", %{out: out, br: br} do
      capture_io(fn ->
        assert_raise RuntimeError, ~r/hailort-legal-info/, fn ->
          Shell.build!(shell_spec(out, br))
        end
      end)
    end

    test "fails the container script", %{out: out, br: br} do
      extract_dir = out <> ".extract"
      defconfig = Path.join(extract_dir, "_nbpr_defconfig.in")
      write!(defconfig, "")

      script = Container.build_script(out, defconfig, br, "hailort", extract_dir, false)
      {output, status} = System.cmd("bash", ["-c", script], stderr_to_stdout: true)

      assert status != 0, output
      refute File.exists?(Path.join(extract_dir, "per-package/hailort"))
    end
  end

  defp shell_spec(out, br) do
    %{
      br_source: br,
      output_dir: out,
      defconfig_text: "",
      br_package: "hailort",
      env: [],
      extra_mounts: []
    }
  end

  defp assert_harvested(pp) do
    assert File.read!(Path.join(pp, "target/usr/lib/libhailort.so.5.3.0")) == "v5"
    refute File.exists?(Path.join(pp, "target/usr/lib/libhailort.so.4.24.0"))
    refute File.exists?(Path.join(pp, "target/lib/modules/hailo1x_pci.ko"))

    licence = File.read!(Path.join(pp, "legal-info/hailort.txt"))
    assert licence =~ "MIT v5"
    refute licence =~ "v4"
  end

  defp write!(path, contents) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
  end
end
