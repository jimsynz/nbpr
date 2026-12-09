defmodule NBPR.Buildroot.Backend.BuildDirTest do
  # Both backends find a package's build dir by asking Buildroot
  # (`make printvars`) rather than globbing `build/<pkg>-*`. The fixture is the
  # case the glob got wrong: a stable output dir holding a stale
  # `hailort-4.24.0` left by another nbpr package next to the just-built
  # `hailort-5.3.0`, plus `hailort-drivers-*`, which `hailort-*` also matches.
  # A stub `make` on PATH answers `printvars` the way Buildroot would.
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
    # Stub Buildroot: every target succeeds; printvars answers for hailort.
    out=
    for arg in "$@"; do
      case "$arg" in
        O=*) out="${arg#O=}" ;;
        printvars)
          printf 'HAILORT_BASENAME_RAW=hailort-5.3.0\\nHAILORT_DIR=%s/build/hailort-5.3.0\\n' "$out"
          exit 0 ;;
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
    spec = %{
      br_source: br,
      output_dir: out,
      defconfig_text: "",
      br_package: "hailort",
      env: [],
      extra_mounts: []
    }

    extract = capture_io(fn -> send(self(), {:extract, Shell.build!(spec)}) end)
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
