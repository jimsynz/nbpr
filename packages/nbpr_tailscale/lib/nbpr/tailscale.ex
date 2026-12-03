defmodule NBPR.Tailscale do
  @moduledoc """
  NBPR package for [`tailscale`](https://github.com/tailscale/tailscale) — the
  Tailscale client, which joins a device to a WireGuard-based tailnet.

  Adds the upstream binaries to the rootfs:

    * `tailscaled` — the daemon that holds the node key and carries the traffic
    * `tailscale` — the CLI that talks to `tailscaled` over its socket, on the
      BEAM's `PATH` so `System.cmd("tailscale", ...)` works

  and generates `NBPR.Tailscale.Tailscaled` — a MuonTrap-supervised GenServer
  you add to your own supervision tree:

      children = [
        {NBPR.Tailscale.Tailscaled, config: "/data/tailscale/tailscaled.json"}
      ]

  ## Joining the tailnet

  Either hand `tailscaled` a config file, or log in once with the CLI.

  **A config file** is declarative and needs no step after boot. Pass its path
  as `:config`:

  ```json
  {
    "Version": "alpha0",
    "AuthKey": "file:/data/tailscale/authkey",
    "Hostname": "my-device",
    "acceptDNS": false
  }
  ```

  `AuthKey` takes the key itself or, prefixed with `file:`, a path to read it
  from. Tailscale labels this schema alpha, so it may change between releases.

  **The CLI** works against the running daemon, and the login persists in the
  state directory:

      System.cmd("tailscale", ["up", "--auth-key=tskey-...", "--accept-dns=false"])

  ## Networking mode

  The daemon defaults to `tun: "userspace-networking"`, which needs nothing from
  the kernel. Connections *to* the device's tailnet address reach its local
  services (SSH, Erlang distribution and so on). Connections *from* the device
  to other tailnet nodes have to go through the proxies `tailscaled` can open:
  set `:socks5_server` or `:outbound_http_proxy_listen` and point the client at
  them.

  For a real `tailscale0` interface, start the daemon with `tun: "tailscale0"`.
  That needs `CONFIG_TUN` in the system kernel. The Raspberry Pi and
  BeagleBone systems build it as a module, so run `modprobe tun` before the
  daemon starts; `nerves_system_x86_64`, `nerves_system_qemu_aarch64` and
  `nerves_system_trellis` don't build it at all. In this mode `tailscaled` also
  programs netfilter rules, and stock Nerves kernels carry only part of the
  netfilter support it expects — try it on your system before relying on it.

  ## DNS

  On Nerves `/etc/resolv.conf` belongs to VintageNet. Accepting the tailnet's
  DNS settings makes `tailscaled` rewrite that file, and the two then overwrite
  each other. Set `acceptDNS` to `false` in the config file, or pass
  `--accept-dns=false` to `tailscale up`.

  ## State

  `tailscaled`'s own default state directory is on the read-only rootfs, so
  `:statedir` defaults to `/data/tailscale`. That directory holds the node key:
  wiping it makes the device register as a new node. The control socket stays at
  `tailscaled`'s default under `/var/run`, which is a tmpfs on Nerves, so the CLI
  finds it without `--socket`.

  `tailscaled` uploads its logs to Tailscale by default. Pass
  `no_logs_no_support: true` to stop that, at the cost of Tailscale support.

  See `NBPR.Tailscale.Tailscaled` for the full option schema.
  """

  use NBPR.BrPackage,
    version: 1,
    br_package: "tailscale",
    description: "The Tailscale client (tailscaled and tailscale)",
    homepage: "https://github.com/tailscale/tailscale",
    artifact_sites: [{:ghcr, "ghcr.io/jimsynz/nbpr"}],
    daemons: [
      tailscaled: [
        path: "/usr/bin/tailscaled",
        opts: [
          config: [
            type: :string,
            flag: "--config",
            doc:
              "Path to a `tailscaled` JSON config file, which can carry the auth key and preferences so the device joins the tailnet with no `tailscale up` step. See the moduledoc for an example."
          ],
          no_logs_no_support: [
            type: :boolean,
            default: false,
            flag: "--no-logs-no-support",
            doc: "Stop uploading logs to Tailscale. This also gives up Tailscale support."
          ],
          outbound_http_proxy_listen: [
            type: :string,
            flag: "--outbound-http-proxy-listen",
            doc:
              "`[ip]:port` for an outbound HTTP proxy into the tailnet (e.g. `localhost:8080`). How the device reaches other tailnet nodes in userspace networking mode."
          ],
          port: [
            type: :integer,
            flag: "--port",
            doc:
              "UDP port for WireGuard and peer-to-peer traffic. Unset lets `tailscaled` pick one, which is fine unless a firewall needs to know it."
          ],
          socket: [
            type: :string,
            flag: "--socket",
            doc:
              "Path of the control socket. The default under `/var/run` works on Nerves, and moving it means passing `--socket` to every `tailscale` command."
          ],
          socks5_server: [
            type: :string,
            flag: "--socks5-server",
            doc:
              "`[ip]:port` for a SOCKS5 proxy into the tailnet (e.g. `localhost:1080`). How the device reaches other tailnet nodes in userspace networking mode."
          ],
          state: [
            type: :string,
            flag: "--state",
            doc:
              "Path of the state file, or `mem:` for an ephemeral node that keeps no state. Unset takes `tailscaled.state` inside `:statedir`."
          ],
          statedir: [
            type: :string,
            default: "/data/tailscale",
            flag: "--statedir",
            doc:
              "Directory for the node key, preferences and certificates. Must be on the writable partition."
          ],
          tun: [
            type: :string,
            default: "userspace-networking",
            flag: "--tun",
            doc:
              "`userspace-networking` needs nothing from the kernel. A device name such as `tailscale0` uses kernel TUN, which needs `CONFIG_TUN`: see the moduledoc."
          ],
          verbose: [
            type: :integer,
            flag: "--verbose",
            doc: "Log verbosity. `0` is the default; higher is noisier."
          ]
        ]
      ]
    ]
end
