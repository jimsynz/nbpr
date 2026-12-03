# nbpr_tailscale

> The Tailscale client (tailscaled and tailscale).

[`tailscale`](https://github.com/tailscale/tailscale) packaged for Nerves. Tracks the upstream Buildroot `tailscale` package — this release wraps **1.78.1**.

Licence: BSD-3-Clause.

## Usage

Add this package to your Nerves project's `mix.exs`:

    {:nbpr_tailscale, "~> 1.0"}

Run `mix deps.get`, then `mix firmware`. The full consumer flow —
including the `firmware:` alias that pulls binaries ahead of the
firmware build, and supervision-tree wiring for daemon-bearing
packages — lives in the [NBPR Getting Started
guide](https://nbpr.hexdocs.pm/getting-started.html). The fastest
path to a working setup is `mix igniter.install nbpr`.

Then start the daemon from your supervision tree:

    children = [
      {NBPR.Tailscale.Tailscaled, config: "/data/tailscale/tailscaled.json"}
    ]

The daemon runs in userspace networking mode by default, so it needs no
kernel support. `NBPR.Tailscale`'s documentation covers joining the
tailnet, kernel TUN mode, and why `acceptDNS` should be `false` on Nerves.

Source: <https://github.com/jimsynz/nbpr>.
