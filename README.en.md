# AI-Wireguard · WireGuard Relay Kit

**Version 0.3.7** · Open source (MIT license, see [LICENSE](LICENSE)).
[中文文档](README.md)

What changed in 0.3.7: a full section-by-section re-audit of the community
install/uninstall/tuning write-up. Two more documentation errata are recorded
(§6 step 4 still used the pre-0.3.5 handshake criterion, contradicting §5's
traffic-based L2 rule; §2 omitted `/run/wg-watchdog.l2` and `.l3` state files),
acceptance records are labelled by OS major version only, and the two remaining
caveats are documented. Script functionality is unchanged from 0.3.6.

What changed in 0.3.6: three gaps surfaced by a community install/uninstall/tuning
write-up are now in the code. User management is grouped as `user add / list / rm / qr`
and **usernames are case-insensitive** (stored lowercase; existing mixed-case users
still resolve). When firewalld is active, `repair`/`install` now open the relay UDP port
(runtime + permanent) and `check` reports a closed port as **FAIL**. A new `uninstall`
subcommand backs up first, removes only the rules this script added, and keeps the
backup unless `--purge` is given. All user-facing input is now case-insensitive:
commands, subcommands, flags, and confirmation prompts (`y`/`yes` accepts, `n`/`no`/Enter
cancels).

What changed in 0.3.5: a static review and a Rocky Linux 8 field report are now
in the code. The core fix: the watchdog L2 no longer treats a stale handshake as
a dead peer — it uses `wg show transfer` rx/tx counters, and only clears an
endpoint when traffic is static **and** the handshake is stale. An L3 SSH
control-plane observer was added (read-only; the only action is unbanning a
whitelisted IP mis-banned by fail2ban). Supply-chain verification
(`WG_UPDATE_SHA256`), a flock config lock, and several small fixes landed too.

What changed in 0.3.2: two field reports (a Debian 11 test report and a RHEL 8 /
Rocky 8 deployment report) are now in the code instead of living as `sed` edits
on one server. Two real defects fixed: `rp_filter=1` (strict mode silently drops
WireGuard return packets as martians) and reliance on `iptables-persistent`
(nonexistent on RHEL, so rules vanished on reboot → clients lost network).
RHEL family is now handled automatically — package names, `kmod-wireguard`,
ELRepo setup, module autoload. Tests went from 33 to 44 and no longer hardcode
the version. `check --json` was added for machine-readable diagnostics.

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

![User management submenu](images/user-menu.png)

## Files

| File | Purpose |
|---|---|
| `wg_relay.sh` | All functionality, 1991 lines (1627 code, 142 blank, 222 comment), idempotent |
| `tests/run.sh` | Reproducible tests, 86 cases, no root and no real iptables needed |
| `tests/server-selftest.sh` | Server self-test: exercises the batch logic on a real server with temporary configs, auto-restores; run it before generating real configs |
| `README.md` | Usage guide (Chinese) |
| `README.en.md` | This file (English) |
| `ROADMAP.md` | Evolution notes, design rationale, to-do list |
| `LICENSE` | MIT license |

## Status & Evolution

**Version 0.3.7** — feature complete, production-ready for a single
machine. Open source software does not have to be perfect before release: ship
what works, state the known limits honestly, and evolve from user feedback.

**2026-12-19 field feedback folded in (version stays 0.3.5, build 2026-12-26):** client configs no
longer hardcode `AllowedIPs = 0.0.0.0/0, ::/0` — the default is IPv4-only, with
`WG_ALLOWED_IPS` for operators who actually have IPv6 egress (a `::/0` route on an
IPv4-only VPS creates a black hole that slows page loads). `check` also verifies
that the watchdog's `RATE` and the persisted `rules.v4` limit both match the
current `WG_RATE`, so L1 self-healing cannot silently restore an old limit. `WG_RATE` (1000) and `WG_DNS` stay as they are:
both are overridable, and measurements show raising the limit alone does not help
when the bottleneck is the cross-border link. dnsmasq, BBR, and health_monitor are
server-side operations and deliberately stay out of the script.

Known limitations:
- Verified on **Ubuntu 18.04 + legacy iptables**, **Debian 11 + nf_tables**,
  **Debian 13 aarch64**, and
  **Rocky Linux 8 / RHEL 8 + firewalld** (`hashlimit`, idempotent `-C` checks,
  and `wg syncconf` all behave). RHEL 9 not separately tested (5.14 has WireGuard
  built in, so it should be simpler than 8). Alpine/BusyBox are incompatible
  (uses process substitution, bash 4+, iproute2).
- shellcheck reports zero warnings, but this is a **suppression baseline**: 14
  warnings are disabled in place with a stated reason. It means every warning was
  reviewed, not that the code was restructured.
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
| `wg-relay install` | Reinstall. **Rotates keys and port**, confirm with `YES` or `y` (case-insensitive) |
| `wg-relay uninstall` | Uninstall. Confirm with `YES` or `y`; backs up first, removes only this script's firewall rules, **keeps the backup** unless `--purge` is given |
| `wg-relay uninstall --purge` | Same, and also deletes the backup directory |
| `wg-relay user add NAME` | Add a client, auto-assign IP, print config and QR code. **Case-insensitive**, stored lowercase |
| `wg-relay user list` | List all clients + online peers |
| `wg-relay user rm NAME` | Remove a client (case-insensitive: `user rm PHONE` removes `phone`) |
| `wg-relay user qr NAME` | Show a client's QR code |
| `wg-relay status` | Raw output (`wg show` + iptables + persistence) |
| `wg-relay help` | Usage and environment variables |
| `wg-relay version` | Version **and build stamp** (`0.3.6 (build 2027-01-02)`) |
| `wg-relay watchdog` | Reinstall/restart the watchdog |
| `wg-relay menu` | Interactive menu |

> Since 0.3.6 user management lives under `user`: `user add` / `user list` / `user rm` /
> `user qr`. The old top-level `add` / `list` / `rm` / `qr` still work as aliases.
>
> **All user-facing input is case-insensitive**: commands and subcommands (`REPAIR`,
> `User Add`), flags (`--JSON`, `--REUSE`, `--PURGE`, `--CHECK`, `--YES`), and confirmation
> prompts (`y`/`Y`/`yes`/`YES`/`Yes` accepts; `n`/`no`/Enter/EOF cancels).

`status` shows the raw state (redacted example below) — keys, port, and internal
addresses are hidden, while the field structure and permissions remain readable
so you can see which lines matter:

![Raw status (redacted)](images/status.png)

## Environment variables

All optional.

| Variable | Default | Meaning |
|---|---|---|
| `WG_SERVER_IP` | auto-detect | Server public IP, for when auto-detection fails or the host is behind NAT |
| `WG_RATE` | `1000` | UDP rate limit, packets/sec per IP. Deliberately conservative: raising it to 20000 did not improve throughput on a link-bound tunnel. If `iptables -L INPUT -v` shows DROP growing, set `WG_RATE=10000` and run `wg-relay repair` to sync the watchdog and persisted rules |
| `WG_STALL_SEC` | `180` | Handshake stall threshold, shared by `check` and the watchdog |
| `WG_DNS` | `1.1.1.1, 8.8.8.8` | DNS written into client configs; override to point at a tunnel-local resolver |
| `WG_ALLOWED_IPS` | `0.0.0.0/0` | Client `AllowedIPs`. Do not add `::/0` without IPv6 egress (black hole); set `"0.0.0.0/0, ::/0"` explicitly if the server has IPv6 |
| `WG_MTU` | `1420` | Tunnel MTU. Drop to 1280 for TUN-style clients (mihomo/sing-box) |
| `WG_SUBNET` | `10.9.0` | Internal prefix; the watchdog follows it |
| `WG_IF` | `wg0` | Interface name |
| `WG_UPDATE_URL` | GitHub raw URL | Where `upgrade` looks for a new version; point it at your own mirror if needed. **Pin it to a commit raw URL in production** |
| `WG_UPDATE_SHA256` | empty | When set, the downloaded script is verified before upgrade and rejected on mismatch; pair with a pinned commit |
| `WG_L3` | `1` | Watchdog L3 SSH control-plane read-only observation; set `0` to disable |
| `WG_SSH_UNIT` | `sshd` | systemd unit name for sshd (may be `ssh` on Debian) |
| `WG_SSH_PORT` | `22` | SSH port used by L3 for listener check and connection count |
| `WG_SSH_WHITELIST` | empty | Extra whitelist IPs (space-separated) auto-unbanned if fail2ban mis-bans them |
| `WG_KEEPALIVE` | `25` | Client `PersistentKeepalive` seconds; `0` omits the field |
| `WG_LOCK` | `1` | `flock` mutex for `add`/`batch`/`rm` (skipped automatically without flock) |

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

**Which build is installed?** `wg-relay version` prints `0.3.5 (build 2026-12-26)`, and the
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
  - The value lives in three places: live iptables, `RATE` in `wg-watchdog.sh`,
    and `/etc/iptables/rules.v4`. `repair` syncs all three; `check` compares them
    so L1 self-healing cannot quietly restore an old value
- Stale rate-limit rules from a previous port are cleaned up automatically

**Persistence**
- Rules are written to `/etc/iptables/rules.v4` and saved via
  `netfilter-persistent` when present
- If `iptables-persistent` is missing, `repair` tries to install it; if that
  fails it says plainly that the rules will be lost on reboot

**Watchdog (three layers, every 2 minutes)**
- **L1 interface layer**: wg0 missing, address lost, `FORWARD` policy flipped back
  to ACCEPT, or rate-limit rule flushed → restart the interface and reconfigure
- **L2 session layer (traffic-based since 0.3.5)**: `wg show transfer` rx/tx
  counters growing = alive, even if the handshake timestamp is old. Only when
  both counters are static **and** the handshake is older than `WG_STALL_SEC`
  does it clear the endpoint to force renegotiation
  - The old logic only looked at `latest-handshakes` (that is rekey time, not
    whether data is flowing), so an active peer that had not rekeyed yet could be
    misjudged as stalled and have its endpoint cleared
  - This is the fix for "tunnel goes dead after the client's home IP changes".
    Peers that never handshaked are left alone (`epoch=0` is skipped)
  - **Backoff**: after clearing a peer once, waits 5/10/15… minutes (capped at 60)
    before touching the same peer again, so an offline device is not acted on
    every 2 minutes or spammed into the log
- **L3 SSH control plane (new in 0.3.5, on by default)**: read-only observation of
  sshd status, `:22` listener, `sshd -t`/`sshd -T`, fail2ban status and
  whitelist mis-bans, and conntrack count. Logs only on state change. The only
  automatic action is unbanning a whitelisted IP mis-banned by fail2ban. It never
  edits sshd config, changes authentication, or restarts sshd. Set `WG_L3=0` to
  disable
- Log at `/var/log/wg-watchdog.log` with a bundled `logrotate` rule

**What self-healing never touches**: keys, port, client configs. Rerunning
`repair` will not invalidate the config on your phone.

## What 0.3.6 Changed

Source: a community write-up on installing, uninstalling, and tuning wg-relay
(2027-01, against 0.3.5 build 2026-12-26). Same rule as before: **what is a gap in
the script goes into code; what is an environment trade-off stays in docs**.

| Item | Before | Now |
|---|---|---|
| firewalld port was a blind spot | The script only wrote iptables. With firewalld active and the port not opened, `check` looked green while clients could not get a single packet in | `repair`/`install` auto-run `--add-port` (runtime + `--permanent`, idempotent) when firewalld is active; `check` reports a closed port as **FAIL** and points to `repair`, open port as OK; the "reload wipes iptables" WARN stays |
| User commands scattered + case-sensitive | `add`/`list`/`rm`/`qr` were top-level; `Phone` and `phone` created two users (and collided on case-insensitive filesystems) | Grouped as `user add / list / rm / qr` (old commands remain as aliases). **Usernames are case-insensitive**: new users are stored lowercase; lookup/remove/QR ignore case and still resolve legacy mixed-case files (`Phone.conf` can be removed with `user rm phone`). `batch` prefixes are normalized and charset-validated too |
| No uninstall subcommand | Manual cleanup per the community checklist — which reads the port after deleting `/etc/wireguard`, runs `rm -rf /root/wg-backups`, and `iptables -F` | New `wg-relay uninstall`: captures the port first, backs up, stops/removes units and files, deletes only this script's iptables rules and restores `FORWARD ACCEPT`, removes the firewalld port, **keeps the backup by default** (`--purge` deletes it), does not auto-remove packages |
| Confirmation words and commands were case-sensitive | `install`/`uninstall`/`upgrade` only accepted uppercase `YES`; `REPAIR`, `User Add`, `--JSON` were rejected | Shared `confirm_yes`: `y`/`Y`/`yes`/`YES`/`Yes` accepts (whitespace tolerated), `n`/`no`/Enter/EOF cancels; top-level commands, `user` subcommands and `--json`/`--reuse`/`--purge`/`--check`/`--yes` flags are lowercased before matching |

Deliberately not adopted: the write-up's `WG_RATE` advice ("1000–3000 is enough, do not
use 10000" — 1000 pps × 1420B ≈ 11 Mbps is exactly the limit that was hit in the field),
its "do not use a tunnel-local DNS" note (the live `10.9.0.1` + dnsmasq setup is a tested
improvement), and its SSH-port/fail2ban hardening advice (outside this project's boundary;
public-key-only and fail2ban are already in place on that environment).

Further documentation errata recorded in 0.3.7: §6 step 4 still stated the
pre-0.3.5 "handshake within 3 minutes" rule, contradicting §5's traffic-based L2
liveness; §2's file inventory omitted `/run/wg-watchdog.l2` and
`/run/wg-watchdog.l3` while listing a non-existent `/var/log/wg-watchdog-l3.log`;
§3.4 used an undefined `$PORT`; §3.3 and the case study recommended
`firewall-cmd --reload` (unnecessary since 0.3.6 and it wipes iptables rules);
§4.4's "only `-P ACCEPT` remains" is inaccurate because other tools' rules are
preserved; §6 step 5's `AF_PACKET` capture sees ingress before netfilter and its
`PONG` leaves from a random source port. Two real caveats remain: changing the
port does not auto-remove the old permanent firewalld port, and
`uninstall --purge` deletes the entire `WG_BACKUPS` directory.

Line count: 1991 lines (1627 code / 142 blank / 222 comment), +168 over 0.3.5; the
effective-code soft cap in ROADMAP is raised from 1500 to 1700 with the rationale there.
Verified with the 86-case mock suite locally and on **Debian 13 aarch64**
(86/86, including the 8-item main menu + user-management submenu), plus a
**Rocky Linux 8** acceptance: `check` reports
firewalld port opened, repair exits 0, core functions OK. The Rocky Linux 8
acceptance used the initial 0.3.6 (85-case suite); the final menu-restructured
build (8-item main menu + user-management submenu, 86 cases) was accepted locally
and on Debian 13, with identical relay runtime behavior.

## What 0.3.5 Fixed

Sources: a static review and a Rocky Linux 8 field report (both from 12-15).
The rule is unchanged: a report only counts as fixed once it is in the code.

### Core defect: L2 treated "stale handshake" as "dead peer"

`latest-handshakes` records key renegotiation (rekey) time, not whether data is
flowing. An active peer that has not rekeyed can go hours without a fresh
handshake; clearing its endpoint on that basis is a false positive, and `check`
shared the same mistake.

- **L2 liveness now uses traffic**: reads `wg show transfer` rx/tx counters.
  Stalled only when both are unchanged **and** the handshake is stale; growing
  counters count as active even with an 11-hour-old handshake
- **State file is now `pk rx tx attempt last`**; reads take the last matching
  line so duplicate rows cannot resurrect an old value
- **`check` shares the same criterion** and reports "handshake stale but traffic
  growing → active"
- Existing backoff (5/10/15… up to 60 min) and the never-handshaked skip remain

### L3 SSH control plane (on by default, `WG_L3=0` disables)

- Read-only: sshd status, SSH port listener, `sshd -t`, `sshd -T` auth params,
  fail2ban status/bans, conntrack count
- State-change-only logging (`/run/wg-watchdog.l3`)
- **Only automatic action**: unban a whitelisted IP mis-banned by fail2ban
  (whitelist = fail2ban `ignoreip` + `WG_SSH_WHITELIST`)
- Boundary: never edits sshd config, changes auth, restarts sshd, or installs
  security software

### Also fixed

| Item | Now |
|---|---|
| Doc drift | README line count unified to the measured basis (`wc -l` 1800 = 1466 code + 135 blank + 199 comment); ROADMAP cap restated as 1500 effective code lines; script header build matches `WG_BUILD` |
| Supply chain | New `WG_UPDATE_SHA256`: when set, the downloaded script is verified before upgrade and rejected on mismatch; pulling from `main` without it prints a warning suggesting a pinned commit |
| `add` rollback | Public-key collision rollback now removes `.key` as well as `.conf` |
| Watchdog sed interpolation | Escapes `\`, `&`, `|` before substitution so special characters in `WG_IF`/`WG_SUBNET` cannot corrupt the generated script |
| Concurrency | `flock` mutex around `add`/`batch`/`rm` (silently skipped where flock is unavailable) |
| Client keepalive | `WG_KEEPALIVE` configurable (default 25; set 0 to omit the line) |
| Menu order | `menu` item 10 was printed between 6 and 7 (showing 1..6,10,7,8,9,0); now 1..10 in order with `0) quit` last, plus a `t_menu_order` test against regression |
| Watchdog banner | The enable message said "L2 handshake check"; now "L2 traffic liveness + L3 SSH observation", matching the three layers |

## What 0.3.2 Fixed

Two field reports are now in the code: the Debian 11 test report (harness defect,
shellcheck baseline) and the RHEL 8 / Rocky 8 deployment report (platform gaps,
two real defects). The policy here is simple — **a report is only fixed when it is
in the code**; a `sed` edit on one live box does not count.

### Two real defects (distribution-independent)

| Severity | Problem | Now |
|---|---|---|
| P0 | `rp_filter` hardcoded to `1` (strict). WireGuard uses asymmetric routing — return packets arrive on `wg0` with public source addresses, the kernel calls them martians and drops them. Symptom: tunnel builds, traffic is intermittent, `dmesg` floods with `martian source`. Found on RHEL 8 | Defaults to `2` (loose), exposed as `WG_RP_FILTER`; `ensure_sysctl` reads `/proc` back to confirm; `check` FAILs when rp_filter is not 2 |
| P0 | Persistence relied on `iptables-persistent`, which RHEL does not have. The script only warned — so **after a reboot NAT/FORWARD were gone and every client lost network** | New `wg-relay-boot.service` (oneshot, runs idempotent `repair` at boot), generated and enabled by `repair`/`install`; `check` upgraded "not persisted" from WARN to FAIL |

### RHEL family now works out of the box (was "unverified")

| Problem | Now |
|---|---|
| Different package names: RHEL needs `wireguard-tools`, not `wireguard`; `qrencode` lives in EPEL | A separate name mapping when `dnf`/`yum` is detected — Debian names are no longer forced onto RPM systems |
| No WireGuard kernel module (RHEL 8 is pinned to 4.18; WireGuard landed in 5.6), `wg-quick up` fails with `Unknown device type` | `ensure_kmod`: try `modprobe` first, install `kmod-wireguard` from ELRepo only if that fails; then write `/etc/modules-load.d/wireguard.conf` so it loads on boot |
| ELRepo `mirrorlist` times out from China; the GPG import prompt makes `yum` hang silently with an empty log | `ensure_rhel_repo` installs the repo, switches to a direct `baseurl`, and imports the key before installing |
| `firewall-cmd --reload` wipes the iptables rules the script wrote — up to 2 minutes of outage until the watchdog runs | `check` warns explicitly when firewalld is running; `persist_firewall` no longer pushes `iptables-persistent` on firewalld systems |
| `$(uname -r)` in a hint string was expanded too early | Fixed in `ensure_kmod` |

### Harness defect (DEF-01, S2)

`t_p0_1_missing_iptables` used `unset -f iptables` to fake "iptables is not installed",
which only holds on a machine that has no iptables. Run on a real server, the
script-under-test invoked the **real iptables** and rewrote the host's INPUT rate-limit
rule to the test port — the test polluted a production firewall.

Fixed with `hide_has()`: "command does not exist" is now a fact the test declares,
not an accident of the environment. The suite (60 cases in 0.3.2, 70 since 0.3.5,
73 after the 12-19 feedback fold-in, 85 in the first 0.3.6 cut and 86 after the
menu restructure) touches nothing on the host.

### Diagnostics

- **`check --json`**: stdout carries only a structured JSON document
  (`version`/`build`/`fail`/`warn`/`checks[]`/`peers[]`); the prose goes to stderr.
  Easier for an AI to read and for pasting into an issue.
- **Every FAIL now names the next action** (`run repair`, `run wg-relay watchdog`, …).
- **shellcheck: zero warnings** — 14 are disabled in place with reasons; no errors.
  This is a suppression baseline, see "Known limitations".
- Tests: 33 → **54**, and no longer hardcode the version (`CUR_VER`/`CUR_BUILD`
  are read from the script under test), so a release no longer breaks the upgrade cases.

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

## On RHEL / Rocky

0.3.2 adapts automatically, but three things are worth knowing — all measured, not theorised.

**1. No minor release of RHEL 8 ships a WireGuard kernel module.**
WireGuard was merged in 5.6; RHEL 8 stays on the 4.18 baseline (`4.18.0-305` through
`4.18.0-553` are patch levels, not new minors) and Red Hat never backported it.
`dnf install wireguard-tools` gives you userspace tools only, and `wg-quick up`
still fails with `Unknown device type`. The module must come from ELRepo as `kmod-wireguard`.

**Whether you need a reboot depends on whether the kmod matches the running kernel**, not
on RHEL itself: ELRepo usually builds for the newest el8 kernel, so if it drags in a new
kernel you have to boot into it. `repair` runs `modprobe` after installing and, on
failure, points you at the DKMS route (`kernel-devel-$(uname -r)` + `gcc` + `make`) —
no reboot, but a rebuild on every kernel upgrade.

**2. `firewall-cmd --reload` wipes the iptables rules this script writes.**
After a reload, `iptables -S FORWARD` contains only `-P FORWARD DROP` and `nat POSTROUTING`
only its policy line — **no NAT means clients lose network immediately**. The watchdog
covers it within 2 minutes; the real fix is running `wg-relay repair` right after the reload.
`check` warns about this whenever firewalld is active.

**3. Stop the client tunnel before you manage the server.**
With `AllowedIPs = 0.0.0.0/0` on the client, SSH traffic to the server's public IP is routed
into the tunnel and then dropped by the firewall policy — you lock yourself out and need
console access. Either stop the tunnel first, or exclude the server IP from the client's
`AllowedIPs`. The generated client config is IPv4-only by default (no `::/0`), which
avoids the IPv6 black hole on servers without IPv6 egress; use `WG_ALLOWED_IPS` to opt in.

Making clients "internet only, no server ports reachable" needs a separate firewalld
policy on top; that is distribution-specific configuration and deliberately not in the
script (the script guarantees forwarding works and FORWARD defaults to DROP).
firewalld 0.8.2 shipped with RHEL 8 has no `policy` objects (0.9+ only), so the official
syntax is unavailable — you need a zone target plus port-scoped rich rules. `ROADMAP.md`
contains the full derivation and the four dead ends tried along the way.

## Generate clients in bulk

Handing out tunnels to a room of 100 machines one `add` at a time is painful — each
call syncs to the kernel and prints a QR code.

**First time using batch? Run the self-test on your server first** (about a minute,
fully automatic, restores the pre-test state afterwards):

```bash
# if you cloned the repo:
bash tests/server-selftest.sh
# if you only installed the single-file wg-relay:
curl -fsSL https://raw.githubusercontent.com/ymf-vet/network/main/tests/server-selftest.sh -o server-selftest.sh
bash server-selftest.sh
```

It walks every stage of the batch logic on your real server using temporary configs —
contiguous default allocation, precise hole refill after `rm --reuse`, orphan configs
counted as occupied, exactly N confs plus one README inside the zip — and ends with
"all clear, safe to generate real configs".

```bash
wg-relay batch                # 100 configs: client100 .. client199
wg-relay batch 30 200         # 30 configs: client200 .. client229
wg-relay batch 50 1 phone     # 50 configs: phone1 .. phone50
```

You get a flat zip: `client100.conf` … `client199.conf` plus a `README.txt` covering
import steps, the address assigned to each file, a reminder that the zip holds every
private key, and the third-party client notes.

**Three ways it differs from looping `add`, all of them about not making mistakes:**

1. **Addresses are incremented in-place, not read back from `wg0.conf`.** `add` picks
   "highest address + 1"; if you write 100 configs first and append the peers at the
   end, all 100 would claim the same IP.
2. **One sync at the very end.** `add` syncs every time; 100 adds means 100 syncs.
   Each batch peer also carries a `#name=client1xx` marker so `wg-relay rm client150`
   removes exactly that one.
3. **All-or-nothing.** A failure at config 60, or a failed zip, restores `wg0.conf` to
   its pre-batch state — no orphan peers holding an address while the client never
   received the config (which would also make a retry fail on duplicate names).

**Capacity**: in the default `10.9.0.0/24`, `.0`/`.1`/`.255` are unusable, leaving
`.2`–`.254` — 253 addresses. `batch` computes the remainder up front and refuses rather
than writing `.256`. Hard cap is 200 per call: beyond that, hand them out in waves
instead of stuffing hundreds of private keys into one archive.

**The zip contains every private key.** Delete it right after distribution; the script
writes it with mode 600. If one device is lost, `wg-relay rm client1xx` revokes only
that one.

Requires the `zip` command (`apt-get install -y zip` / `dnf install -y zip`).

**Where the zip goes**: the current directory by default, falling back to `/root` when
that is not writable. Override with `WG_BATCH_OUT=/some/dir wg-relay batch`. It never
lands in `/usr/local/` — that holds executables, not archives full of private keys.

## Change the port only, not the keys

When the tunnel "suddenly stops connecting" or throughput falls off a cliff,
first separate a fault from interference. **Do not run `install`** — it rotates
both keys and port, and every client has to re-import its config.

The minimal move is the port alone:

```bash
wg-relay check                                          # confirm it is not the interface or rules
sed -i 's/^ListenPort.*/ListenPort = <new-port>/' /etc/wireguard/wg0.conf
systemctl restart wg-quick@wg0
wg-relay repair                                         # rebuild + persist rules (the old port's rule is cleaned up)
```

Update the `Endpoint` port in client configs too, or the handshake will not
succeed — the script cannot do that part for you.

## Tests

```bash
bash tests/run.sh          # 86 cases
bash tests/run.sh P1       # only cases whose name contains P1
```

Seconds on Linux; on Windows/Git Bash every process spawn goes through the
security agent, so the same suite takes minutes (around 15 measured here).

There is also a self-test that runs **on the real server**: `tests/server-selftest.sh`.
The mock suite checks script logic; the server self-test additionally checks that the
script logic matches your actual environment (subnet, installed version, zip, address
accounting). Run it before your first `batch` — see "Generate clients in bulk".

### Real-server verification (0.3.5)

Beyond the mock suite, the 0.3.5 candidate was run **read-only** on a real relay box
(**Rocky Linux 8 / RHEL 8 + firewalld**, 1 core / 1 GB, kernel 4.18), without deploying
or touching the live config:

- `bash -n` passes; the script's own `version` prints `0.3.5 (build 2026-12-17)`
- `check`: 0 FAIL / 2 WARN (same as 0.3.2 — ambient firewalld and one stalled peer)
- `check --json`: valid JSON, `peers` reports `stalled` correctly
- `wg show transfer` rx/tx counters and `latest-handshakes` are both readable on this
  box — the data source L2 traffic-liveness depends on works with RHEL 8's `wireguard-tools`

The full `tests/run.sh` suite was **not** run on that server (it is a mock suite, designed
to run locally), and no `install`/`upgrade` was performed — those change the live
interface and need a scheduled window. The mock suite covers logic and rule text; real-server
verification covers "does the script parse on the target distro, are the data sources
readable, is the output sane".

> That server currently runs 0.3.2's `wg-relay` plus a three-layer watchdog patched in place on 12-15
> (`/usr/local/bin/wg-watchdog.sh`), whose state files are `/run/wg-watchdog.state` and
> `/run/wg-watchdog-l3.state`; 0.3.5 goes back to `/run/wg-watchdog.l2` and `/run/wg-watchdog.l3`.
> **After upgrading to 0.3.5 and regenerating the watchdog the old state files are abandoned**;
> the first run is treated as having no history, which is expected.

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
