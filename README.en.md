# AI-Wireguard · WireGuard Relay Kit

**Version 0.2** · Open source (MIT license, see [LICENSE](LICENSE)).
[中文文档](README.md)

What changed in 0.2: deployment now has two paths — the recommended one pulls
the script directly on the server, with a local-relay fallback for the case
where the local machine can reach GitHub but the server cannot. See "Deployment".

> **About the namespace**: This is infrastructure tooling for ymf-vet (a network
> substrate), not part of the yumafen knowledge system. It is fully general-purpose
> and usable by anyone. See "Why under ymf-vet?" below.

**A WireGuard relay in a single bash file. No Web UI, no database, no daemon.**
**Config is the data; the kernel is the index.**

Hardening, rate limiting, watchdog, and health check all live in `wg_relay.sh` —
it depends on no external config or runtime. Copy this folder to any Debian/Ubuntu
machine, run `repair`, and you have a service.

```
wg-relay menu   interactive menu
```

![Interactive menu](images/menu.png)

## Files

| File | Purpose |
|---|---|
| `wg_relay.sh` | All functionality, ~575 lines, idempotent |
| `README.md` | Usage guide (Chinese) |
| `README.en.md` | This file (English) |
| `ROADMAP.md` | Evolution notes, design rationale, to-do list |
| `LICENSE` | MIT license |

## Status & Evolution

**Version 0.2 (open source)** — feature complete, production-ready for a single
machine. Open source software does not have to be perfect before release: ship
what works, state the known limits honestly, and evolve from user feedback.

Known limitations:
- Only tested on Ubuntu 18.04 + legacy iptables. Debian 10+ (nft backend) and
  RHEL-family systems are unverified; Alpine/BusyBox are incompatible (uses
  process substitution, bash 4+, iproute2).
- Not shellcheck-clean.
- No reproducible test suite.
- The default subnet is `10.9.0.0/24` (254 clients) — sized for a relay, not
  for large-scale device management. See `ROADMAP.md` for the reasoning.

Evolution has no preset version numbers or dates — compatibility, shellcheck,
tests, and documentation improve in response to real usage. See `ROADMAP.md`
for the to-do list and design rationale.

**Quickest sanity check**: hand the script to someone who just installed Ubuntu,
say "set up a VPN with this", and see if they get through. If they do, usability
is proven; where they get stuck is what needs fixing next.

## Deployment

The script only needs to live on the **server** — your local machine's OS is
irrelevant, it never runs the script. There are two ways to get it there;
**prefer the first**.

**Option 1 (recommended): pull directly on the server**

All you need is SSH access. The server fetches the script from GitHub itself —
no local machine involved, nothing to download first:

```bash
ssh root@<SERVER_IP>
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh -o /usr/local/bin/wg-relay
chmod 755 /usr/local/bin/wg-relay
wg-relay repair
```

Don't drop `-L` — it makes curl follow redirects; without it you may get an
empty file on some networks. Save to a file first rather than `curl | bash`, so
you can `head` it before running.

**Option 2 (exception): local can reach GitHub, but the server can't**

In some cases (common on mainland-China networks) your local machine can open
GitHub but the server cannot pull. Then use the local machine as a relay:

1. Open `https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh` in
   your local browser and save as `wg_relay.sh` (or `curl -fsSL <that URL> -o
   wg_relay.sh` if curl is available; Windows 7/XP have no built-in curl — use
   the browser or PowerShell's `Invoke-WebRequest`).
2. Copy it to the server:
```bash
scp wg_relay.sh root@<SERVER_IP>:/usr/local/bin/wg-relay
```
3. Log in and run:
```bash
ssh root@<SERVER_IP> "chmod 755 /usr/local/bin/wg-relay && wg-relay repair"
```

Both paths end the same way — `repair` installs dependencies, generates keys,
creates the config, starts the service, configures the firewall, and installs
the watchdog. Works on a fresh machine too.

## Commands

| Command | Purpose |
|---|---|
| `wg-relay check` | **Health check — first step in troubleshooting.** Verdicts on interface / firewall / peer sessions / resources |
| `wg-relay repair` | Repair. Idempotent, safe to rerun; never touches keys or ports |
| `wg-relay install` | Reinstall. **Rotates keys and port**, requires typing YES |
| `wg-relay add NAME` | Add a client, auto-assign IP, print config and QR code |
| `wg-relay rm NAME` | Remove a client |
| `wg-relay list` | List all clients + online peers |
| `wg-relay qr NAME` | Show a client's QR code |
| `wg-relay status` | Raw output (`wg show` + iptables) when you want the details |
| `wg-relay version` | Show version |
| `wg-relay watchdog` | Reinstall/restart the watchdog |
| `wg-relay menu` | Interactive menu |

`status` shows the raw state (redacted example below) — keys, port, and internal
addresses are hidden, while the field structure and permissions remain readable
so you can see which lines matter:

![Raw status (redacted)](images/status.png)

## What's Built In

**Networking**
- `ip_forward` + security baseline (syncookies, rp_filter, no redirects,
  log_martians) written to `/etc/sysctl.d/`
- `FORWARD` defaults to `DROP`; only established conntrack traffic and wg0
  traffic pass — prevents the host becoming an open proxy
- NAT masquerading
- UDP port hashlimit of 20 packets/sec per IP — anti-flood for the tunnel

**Watchdog (two layers)**
- **L1 interface layer**: wg0 missing, address lost, or iptables rules flushed →
  restart the interface and reconfigure
- **L2 session layer**: peer handshake stalled for over 180 seconds → clear the
  endpoint to force renegotiation
  - This is the fix for "tunnel goes dead after the client's home IP changes".
    The original watchdog only checked the interface and had no idea the
    handshake had stopped
  - Peers that never handshaked are left alone (`epoch=0` is skipped)
  - Threshold is tunable via the `WG_STALL_SEC` environment variable

**What self-healing never touches**: keys, port, client configs. Rerunning
`repair` will not invalidate the config on your phone.

## Troubleshooting Rule of Thumb

**Don't trust the `latest handshake` wording — trust `check`'s verdict.**

`wg show` saying "1 hour ago" looks like a fresh connection, but the session
may be long dead. `wg-relay check` computes it for you:

```
[ OK ] 1 peer total: 0 active / 1 stalled / 0 never-connected
  [WARN] bQYXrmk4auUo…  203.0.113.77:33739   handshake 3675s ago

  A stalled peer usually means:
    · the client's public IP changed (home dial-up / modem reconnect is the common case)
    · the client is offline or a firewall is blocking UDP <your port>
```

Then act on the hint — have the client reconnect, or verify the endpoint address.

A real health-check output (redacted): the port, hostname, and timestamps are
hidden, but the `[ OK ]` / `[WARN]` verdicts and fix hints are left intact.

![Health check output (redacted)](images/check.png)

## Why under ymf-vet?

`ymf-vet` is the organization for projects related to yumafen — a veterinary
knowledge-engineering system with 16 specialized document modules, case files,
and an expert pack. This project is **not** part of that knowledge system.
It is infrastructure behind it: a remote-access relay for development and
collaboration.

It is open-sourced for two reasons: first, it is fully general-purpose — anyone
who needs a stable relay can use it, and it has nothing to do with veterinary
medicine; second, it grew out of real operational incidents (a full disk, a
home IP change that killed the tunnel, a watchdog that silently did nothing),
and those are pitfalls worth helping others avoid.

The organization name is just an ownership label, not a claim of functional
relationship. **The tool is generic; it lives here because the project it serves lives here.**

## Other

- `ROADMAP.md` — evolution notes and design rationale
- `LICENSE` — MIT license (Copyright 2026 Mark-ymf)

If you hit a problem, just run `wg-relay check` and paste its output — it is
already a reproducible diagnostic report.
