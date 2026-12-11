# AI-Wireguard · WireGuard Relay Kit

**Version 0.3** · Open source (MIT license, see [LICENSE](LICENSE)).
[中文文档](README.md)

What changed in 0.3: an external field test on a fresh Debian 11 minimal image
found 2 P0 defects — the script printed `[ OK ]` while the firewall did nothing.
0.3 fixes those two plus 4 P1s, adds a reproducible test suite, and adds
`upgrade` (diagnose first; when diagnosis fails it changes nothing).

What changed in 0.2: deployment has two paths — the recommended one pulls the
script directly on the server, with a local-relay fallback for the case where
the local machine can reach GitHub but the server cannot.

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
| `wg_relay.sh` | All functionality, 995 lines, idempotent |
| `tests/run.sh` | Reproducible tests, 33 cases, no root and no real iptables needed |
| `README.md` | Usage guide (Chinese) |
| `README.en.md` | This file (English) |
| `ROADMAP.md` | Evolution notes, design rationale, to-do list |
| `LICENSE` | MIT license |

## Status & Evolution

**Version 0.3 (open source)** — feature complete, production-ready for a single
machine. Open source software does not have to be perfect before release: ship
what works, state the known limits honestly, and evolve from user feedback.

Known limitations:
- Verified on **Ubuntu 18.04 + legacy iptables** and **Debian 11 + nf_tables**
  (`hashlimit`, idempotent `-C` checks, and `wg syncconf` all behave). RHEL-family
  systems are unverified; Alpine/BusyBox are incompatible (uses process
  substitution, bash 4+, iproute2).
- Not shellcheck-clean (no shellcheck available in the dev environment; unverified,
  not known-broken).
- The test suite is mock-level: it validates script logic and rule contents, not
  real kernel forwarding or a real systemd start.
- The default subnet is `10.9.0.0/24` (254 clients) — sized for a relay, not
  for large-scale device management. See `ROADMAP.md` for the reasoning.
- Debian 10+/Ubuntu 18.04+ are supported, but **EOL distributions have 404ing
  mirrors** (Debian 11's `curl` is one). `repair` then names the package that
  failed instead of carrying on; use `ubuntu pro attach` or upgrade to 22.04/24.04.

Evolution has no preset version numbers or dates — compatibility, shellcheck,
tests, and documentation improve in response to real usage. See `ROADMAP.md`
for the to-do list and design rationale.

### AI first

The project is called AI-Wireguard: "AI" is not decoration, AI is the primary
user. A single file, subcommands, and verdict-style output exist so that both
humans and AI assistants can read the source and check themselves. For AI:

1. Run `wg-relay check` first — it is read-only. Only then decide on `repair`;
   never jump straight to `install`.
2. **Do not trust the `[ OK ]` lines alone** — cross-check with `iptables -S`,
   `iptables -t nat -S`, `systemctl is-active wg-quick@wg0`, and `wg show`.
3. Back up before changing anything; keep the full output when something fails.
4. When reporting a problem, include the script version, the distribution, and
   the full `check` output.

Humans get a minimal quickstart — the three lines under "Deployment".

**Quickest sanity check**: hand the script and this README to an AI assistant and
just say "deploy and verify this on Debian 11". Can it find the case where the
script prints `[ OK ]` but nothing actually took effect? If yes, the docs are
clear enough; if not, the docs are what needs fixing.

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
GitHub but the server cannot pull. Use the local machine as a relay, two steps:

```bash
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/wg_relay.sh -o wg_relay.sh
scp wg_relay.sh root@<SERVER_IP>:/usr/local/bin/wg-relay
ssh root@<SERVER_IP> "chmod 755 /usr/local/bin/wg-relay && wg-relay repair"
```

Both paths end the same way — `repair` installs dependencies (iptables included),
generates keys, creates the config, starts the service, configures and persists
the firewall, and installs the watchdog. Works on a fresh machine, and it also
produces a `client.conf` you can import right away.

## Commands

| Command | Purpose |
|---|---|
| `wg-relay check` | **Health check — first step in troubleshooting.** Verdicts on interface / firewall / persistence / peer sessions / resources |
| `wg-relay repair` | Repair. Idempotent, safe to rerun; never touches keys or ports |
| `wg-relay upgrade` | **Self-upgrade.** Diagnoses the environment first; upgrades only when healthy, otherwise touches nothing |
| `wg-relay upgrade --check` | Check only; exit code 10 when an update is available |
| `wg-relay install` | Reinstall. **Rotates keys and port**, requires typing YES |
| `wg-relay add NAME` | Add a client, auto-assign IP, print config and QR code |
| `wg-relay rm NAME` | Remove a client |
| `wg-relay list` | List all clients + online peers |
| `wg-relay qr NAME` | Show a client's QR code |
| `wg-relay status` | Raw output (`wg show` + iptables + persistence) |
| `wg-relay help` | Usage and environment variables |
| `wg-relay version` | Version **and build stamp** (`0.3 (build 2026-12-12)`) |
| `wg-relay watchdog` | Reinstall/restart the watchdog |
| `wg-relay menu` | Interactive menu |

`status` shows the raw state (redacted example below) — keys, port, and internal
addresses are hidden, while the field structure and permissions remain readable
so you can see which lines matter:

![Raw status (redacted)](images/status.png)

## Environment variables

All optional.

| Variable | Default | Meaning |
|---|---|---|
| `WG_SERVER_IP` | auto-detect | Server public IP, for when auto-detection fails or the host is behind NAT |
| `WG_RATE` | `1000` | UDP rate limit, packets/sec per IP. The default already exceeds typical home links |
| `WG_STALL_SEC` | `180` | Handshake stall threshold, shared by `check` and the watchdog |
| `WG_DNS` | `1.1.1.1, 8.8.8.8` | DNS written into client configs |
| `WG_MTU` | `1420` | Tunnel MTU. Drop to 1280 for TUN-style clients (mihomo/sing-box) |
| `WG_SUBNET` | `10.9.0` | Internal prefix; the watchdog follows it |
| `WG_IF` | `wg0` | Interface name |
| `WG_UPDATE_URL` | GitHub raw URL | Where `upgrade` looks for a new version; point it at your own mirror if needed |

## Self-upgrade

```bash
wg-relay upgrade            # check → diagnose → confirm → upgrade → verify
wg-relay upgrade --check    # check only (exit 10 when an update exists; cron-friendly)
wg-relay upgrade --yes      # non-interactive, for timers; still refuses when diagnosis fails
```

Diagnose first, change later. Any failed gate stops the whole thing:

1. Remote unreachable (common for mainland-China servers) → error with a manual path, nothing touched
2. Same version **and** same build → `already up to date, nothing changed`
3. Same version, different build → treated as a new build and goes through diagnosis
   (one version number may have been patched several times; comparing versions alone misses it)
4. Local newer than remote (mid-development) → never downgrades
5. **Environment diagnosis**: systemd and iptables present, disk space, `bash -n` on the
   download, plausible file size, and **whether the current health check has any FAIL**
6. All green → back up to `wg-relay.bak-<version>-<build>` → replace → `repair` → `check`
7. `repair` fails → **automatic rollback** to the backup, then `repair` again

Gate 5 refusing on a FAIL is deliberate: stacking a new version on a broken environment
turns one problem into two. So this output is normal and intended — **update found, but
not upgradable right now**:

```
[INFO] 发现新版本：0.3 → 0.4
[INFO] 升级前诊断环境（不改任何东西）...
[WARN] 诊断：当前体检有 FAIL 项，先把问题修掉再升级（跑 wg-relay check 看详情）
[FAIL] 检测到 0.4，但当前环境不适合升级，未做任何改动。修好上面的问题后再跑 wg-relay upgrade
```

**Which build is installed?** `wg-relay version` prints `0.3 (build 2026-12-12)`, and the
first line of `check` carries the same stamp. When one version number has been patched
several times, that line is how you tell your copy from the server's.

**No timer is installed by default.** Automatically pulling code off the network and
installing it as root is the single action in this project most likely to leave you
unable to connect. If you want it automated, the recipe is yours to write:

```ini
# /etc/systemd/system/wg-relay-upgrade-check.service
[Unit]
Description=Check for wg-relay updates
[Service]
Type=oneshot
ExecStart=/usr/local/bin/wg-relay upgrade --check
```

Swap `--check` for `--yes` to auto-upgrade — **think before you do**: from then on,
changes to the script no longer pass through your confirmation.

## What's Built In

**Networking**
- `ip_forward` + security baseline (syncookies, rp_filter, no redirects,
  log_martians) written to `/etc/sysctl.d/`
- `FORWARD` defaults to `DROP`; only established conntrack traffic and wg0
  traffic pass — prevents the host becoming an open proxy
- NAT masquerading
- UDP port hashlimit of **1000 packets/sec per IP** (`WG_RATE` tunable)
  - The rule sits on `INPUT --dport <port>`, so it matches packets the **client sends**.
    It caps upstream directly, but also **throttles downstream indirectly** — TCP downloads
    need return ACKs, and ACKs travel through this same rule. Reading the code alone makes
    it easy to assume "upstream only" and mis-size the value
  - Counted per **source IP**: everything behind one home NAT shares a single
    quota, so phone and laptop compete for the same 1000
- Stale rate-limit rules from a previous port are cleaned up automatically

**Persistence**
- Rules are written to `/etc/iptables/rules.v4` and saved via
  `netfilter-persistent` when present
- If `iptables-persistent` is missing, `repair` tries to install it; if that
  fails it says plainly that the rules will be lost on reboot

**Watchdog (two layers, every 2 minutes)**
- **L1 interface layer**: wg0 missing, address lost, `FORWARD` policy flipped back
  to ACCEPT, or rate-limit rule flushed → restart the interface and reconfigure
- **L2 session layer**: peer handshake stalled for over `WG_STALL_SEC` → clear the
  endpoint to force renegotiation
  - This is the fix for "tunnel goes dead after the client's home IP changes".
    The original watchdog only checked the interface and had no idea the
    handshake had stopped
  - Peers that never handshaked are left alone (`epoch=0` is skipped)
  - **Backoff**: after clearing a peer once, waits 5/10/15… minutes (capped at 60)
    before touching the same peer again, so an offline device is not acted on
    every 2 minutes or spammed into the log
- Log at `/var/log/wg-watchdog.log` with a bundled `logrotate` rule

**What self-healing never touches**: keys, port, client configs. Rerunning
`repair` will not invalidate the config on your phone.

## What 0.3 Fixed

From a field test on a fresh Debian 11 machine (2026-12-11). The core problem was
not missing features but **invisible failure**: `set -uo pipefail` without `-e`,
`2>/dev/null` on every iptables call, and an unconditional `[ OK ]` at the end.

| Severity | Problem | Now |
|---|---|---|
| P0 | `iptables` was never installed (Debian 11 minimal ships only nft), so every rule failed silently while `repair` returned 0 | iptables is a dependency; `ensure_firewall` fails hard up front and re-verifies the rules before printing OK |
| P0 | `install` skipped `ensure_sysctl`; on a fresh machine `ip_forward=0` and clients had no internet | `install` enables forwarding first and reads `/proc` back to confirm |
| P1 | `repair` brought the interface up by hand, leaving the systemd unit inactive, so the watchdog's L1 `restart` failed with "already exists" — self-healing was dead | Always `systemctl enable --now`; a hand-started interface is handed over to systemd |
| P1 | 20 packets/sec ≈ 224 kbps — unusable for a single client | Default 1000/s, tunable via `WG_RATE` |
| P1 | Rules were not persisted; after reboot `FORWARD DROP` and the rate limit vanished silently | `persist_firewall` + a "persisted?" item in `check` |
| P1 | A fresh `repair` produced no `client.conf`; `add client` then created a duplicate peer and broke `wg syncconf` | `repair` generates `client.conf`; `add` refuses an existing public key |
| P2 | Watchdog hard-coded `IF`/`SUBNET` — changing the subnet restarted the interface every 2 minutes | Interpolated at generation time |
| P2 | L2 cleared endpoints with no backoff and the log had no rotation | Backoff + logrotate |
| P2 | `check` parsed the `FORWARD` policy from the first line of `-S` | Matches `-P FORWARD DROP` directly |
| P2 | `check` hard-coded a 180s "active" threshold, drifting from `WG_STALL_SEC` | Shared variable |
| P3 | `server_ip` needed curl, absent from minimal images | Uses `ip route get` first; curl is only an enhancement |
| P3 | `backup` died when `/etc/wireguard` did not exist | Skipped when absent |
| P3 | No `help` subcommand; `[ -- ]` read like a fault | `help` exits 0 and lists env vars; the label is now `[IDLE]` |
| new | No way to know a newer version exists; manual pscp is error-prone | `upgrade`: check → diagnose → upgrade only when healthy → roll back on failure; no timer by default |

The fix also uncovered a trap of my own making: under `set -o pipefail`,
`iptables -S | grep -q` makes the upstream get SIGPIPE when `grep -q` exits
early, so the whole pipeline is reported as failed — rules that exist get called
missing, and the watchdog would restart the interface every 2 minutes. It now
captures `iptables -S` into a variable and matches against that.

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

## Clients: third-party apps and split tunnelling

`client.conf` ships with `PersistentKeepalive = 25`, so the official WireGuard app and
`wg-quick` work out of the box and you can skip this section.

**On mihomo / sing-box / Clash you must add `persistent-keepalive: 25` yourself.** Their
`wireguard` outbound does not inherit it, and the failure mode is deceptive:

- The same target succeeds once in three tries
- Errors like `dial tcp 10.9.0.3:xxxxx->1.2.3.4:443: context deadline exceeded`
- Intermittent DNS timeouts inside the tunnel (`all DNS requests failed ... i/o timeout`)
- Meanwhile the server looks healthy: handshakes, counters, `systemctl is-active` all fine

The cause is CGNAT: the UDP mapping silently expires, packets coming back from the server
are dropped, and WireGuard only re-handshakes when it has traffic — so every new connection
waits for one.

Two companions:

- **Drop MTU to 1280** (`WG_MTU=1280`, or on the client side)
- **In TUN mode, exclude the server IP**: `route-exclude-address: <SERVER_IP>/32`.
  Otherwise the tunnel's own UDP to the server is captured by its own virtual interface and
  loops — the tunnel never comes up and even SSH times out. The `/27` `/29` fragments that
  appear in the routing table are normal: together they carve the server address out so it
  leaves via the physical NIC

**Never verify TUN with a browser** (it reads the system proxy, so you are testing the proxy
path, not the tunnel):

```bash
curl --noproxy '*' https://www.google.com     # raw socket, ignores every proxy setting
curl --noproxy '*' https://ipinfo.io/ip       # egress IP should equal the server IP
curl --noproxy '*' https://www.baidu.com      # domestic traffic still direct
```

Two traps to avoid when debugging:

- **Do not judge loss with `ping` to the tunnel address.** The userspace stack does not
  answer ICMP; a measured "80% loss" is pure artefact
- **Do not trust the handshake time alone.** A healthy handshake and a working data path
  are separable facts

## Reading the watchdog log

```bash
tail -20 /var/log/wg-watchdog.log
```

| What you see | Meaning |
|---|---|
| Repeated `L2 stalled peer ... clearing endpoint` while the client is actually online | Usually not the client — the path is being interfered with or dropping packets |
| No L2 entries at all, yet `check` reports stalls | More likely client-side (NAT timeout, firewall blocking UDP) |
| `L1 broken, repairing` | The interface or firewall rules really did drop; this is the self-heal working |

After clearing a peer's endpoint the watchdog backs off 5/10/15… minutes (capped at 60),
so a healthy box will not fill the log; dense entries are a signal about the path.
Logrotate keeps four weekly files.

## An honest note on speed and stability

Measured: China Telecom home link → US East, WireGuard tunnel, 1 vCPU / 977 MB server.

| Metric | Measured |
|---|---|
| Downstream peak | 9–10 Mbps (5–10 range) |
| Upstream | 3.6 Mbps |
| Tunnel RTT | 302 ms, mdev 2.8 ms, 0% loss |

- **1080p just barely works** (1.2–1.9× headroom, not comfortable); 720p is smooth; 4K is not
- **The "sluggish" feeling is RTT, not bandwidth**: at 300 ms a TLS handshake costs 600 ms,
  so a 20-request page adds seconds to first paint. Same 10 Mbps with 50 ms RTT would feel
  far better than more bandwidth at 300 ms
- **Raising the rate limit does not help**: going from 1000 to 20000 made the same 50 MB
  download slower (9.85 → 5.15 Mbps). The link is the bottleneck, so the default sits at
  "just high enough not to be one"
- **Do not hammer speed tests**: encrypted UDP at volume gets flagged. One session went from
  usable to unusable in 16 minutes (15% cross-border loss). For long-term stability the
  transport matters more than the parameters (TCP-obfuscated protocols; out of scope here)

## Change the port only, not the keys

When the tunnel "suddenly stops connecting" or throughput falls off a cliff,
first separate a fault from interference. **Do not run `install`** — it rotates
both keys and port, and every client has to re-import its config.

The minimal move is the port alone:

```bash
wg-relay check                                          # confirm it is not the interface or rules
sed -i 's/^ListenPort.*/ListenPort = 38743/' /etc/wireguard/wg0.conf
systemctl restart wg-quick@wg0
wg-relay repair                                         # rebuild + persist rules (the old port's rule is cleaned up)
```

Update the `Endpoint` port in client configs too, or the handshake will not
succeed — the script cannot do that part for you.

## Tests

```bash
bash tests/run.sh          # 33 cases
bash tests/run.sh P1       # only cases whose name contains P1
```

Seconds on Linux; on Windows/Git Bash every process spawn goes through the
security agent, so the same suite takes minutes (3–5 measured here).

Nothing touches the real system: `iptables`/`wg`/`systemctl`/`ip`/`apt-get`/`curl` are
replaced by mocks that record calls and keep state files, so it runs as a normal
user and even under Git Bash on Windows. The assertions target **behaviour**:
missing iptables must fail loudly, `install` must enable forwarding first, two
`repair` runs must produce an identical rule set, the watchdog must not act twice
on the same peer within minutes, and **an upgrade must leave every file untouched
when the health check has a FAIL**.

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
