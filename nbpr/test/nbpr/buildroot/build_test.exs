defmodule NBPR.Buildroot.BuildTest do
  use ExUnit.Case, async: false

  alias NBPR.Buildroot.Build

  describe "make_args/2" do
    test "prepends `O=<dir>` to the target list" do
      assert Build.make_args("/tmp/out", ["olddefconfig"]) == ["O=/tmp/out", "olddefconfig"]

      assert Build.make_args("/tmp/out", ["jq-rebuild"]) == ["O=/tmp/out", "jq-rebuild"]
    end
  end

  describe "build_env/0" do
    test "exposes the shared BR download cache via BR2_DL_DIR" do
      env = Build.build_env()

      assert {"BR2_DL_DIR", path} = List.keyfind(env, "BR2_DL_DIR", 0)
      assert String.contains?(path, "buildroot-dl")
    end
  end

  describe "dir_vars/1" do
    test "names the make variables holding the build dir and licence-dir name" do
      assert Build.dir_vars("docker-cli") == {"DOCKER_CLI_DIR", "DOCKER_CLI_BASENAME_RAW"}

      assert Build.dir_vars("spdlog_hailort") ==
               {"SPDLOG_HAILORT_DIR", "SPDLOG_HAILORT_BASENAME_RAW"}
    end
  end

  describe "printvars_args/2" do
    test "asks for both variables in one silent printvars call" do
      assert Build.printvars_args("/tmp/out", "docker-cli") == [
               "O=/tmp/out",
               "-s",
               "printvars",
               "VARS=DOCKER_CLI_DIR DOCKER_CLI_BASENAME_RAW"
             ]
    end
  end

  describe "parse_printvars/1" do
    test "maps NAME=value lines, keeping any `=` inside a value" do
      output = """
      DOCKER_CLI_BASENAME_RAW=docker-cli-27.5.1
      DOCKER_CLI_DIR=/out/build/docker-cli-27.5.1
      ODD=a=b
      """

      assert Build.parse_printvars(output) == %{
               "DOCKER_CLI_BASENAME_RAW" => "docker-cli-27.5.1",
               "DOCKER_CLI_DIR" => "/out/build/docker-cli-27.5.1",
               "ODD" => "a=b"
             }
    end

    test "ignores lines without an `=`" do
      assert Build.parse_printvars("make: Nothing to be done\nX_DIR=/b\n") == %{"X_DIR" => "/b"}
    end
  end
end
