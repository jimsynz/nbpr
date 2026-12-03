defmodule NBPR.TailscaleTest do
  use ExUnit.Case, async: true

  alias NBPR.Tailscale.Tailscaled

  test "package metadata is well-formed" do
    pkg = NBPR.Tailscale.__nbpr_package__()

    assert pkg.module == NBPR.Tailscale
    assert pkg.name == :tailscale
    assert pkg.version == 1
    assert pkg.br_package == "tailscale"
    assert pkg.description == "The Tailscale client (tailscaled and tailscale)"
    assert pkg.homepage == "https://github.com/tailscale/tailscale"
    assert pkg.artifact_sites == [ghcr: "ghcr.io/jimsynz/nbpr"]
    assert pkg.kernel_modules == []

    assert [tailscaled] = pkg.daemons
    assert tailscaled.name == :tailscaled
    assert tailscaled.module == Tailscaled
    assert tailscaled.path == "/usr/bin/tailscaled"
  end

  describe "argv/1" do
    # Userspace networking is the only mode that works on every Nerves kernel,
    # and tailscaled's own state default is on the read-only rootfs.
    test "the defaults run in userspace with state on the writable partition" do
      argv = Tailscaled.argv([])

      assert flag_value(argv, "--statedir") == "/data/tailscale"
      assert flag_value(argv, "--tun") == "userspace-networking"
      refute "--no-logs-no-support" in argv
    end

    test "it passes the config file, the proxies and kernel TUN when asked" do
      argv =
        Tailscaled.argv(
          config: "/data/tailscale/tailscaled.json",
          socks5_server: "localhost:1080",
          tun: "tailscale0",
          no_logs_no_support: true
        )

      assert flag_value(argv, "--config") == "/data/tailscale/tailscaled.json"
      assert flag_value(argv, "--socks5-server") == "localhost:1080"
      assert flag_value(argv, "--tun") == "tailscale0"
      assert "--no-logs-no-support" in argv
    end
  end

  defp flag_value(argv, flag) do
    argv
    |> Enum.drop_while(&(&1 != flag))
    |> Enum.at(1)
  end
end
