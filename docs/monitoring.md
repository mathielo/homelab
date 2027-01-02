# Monitoring & Dashboards

Prometheus, Alertmanager, Loki, Promtail, Grafana and smartctl-exporter are deployed by ArgoCD from
`k3s/apps/monitoring/`. Grafana is at [`grafana.m6o.dev`](https://grafana.m6o.dev).

## Scrape jobs

`kubernetes-api-servers`, `kubernetes-nodes` (kubelet), `kubernetes-nodes-cadvisor`,
`kubernetes-pods`, `kubernetes-service-endpoints` (node-exporter + kube-state-metrics),
plus two explicit jobs in `prometheus/values.yaml`:

| Job        | Target                                       | Why it needs an explicit job                           |
| ---------- | -------------------------------------------- | ------------------------------------------------------ |
| `longhorn` | `longhorn-backend` endpoints, `manager` port | Annotation-based discovery doesn't pick the manager up |
| `pihole`   | `10.10.53.51:9100`, `10.10.53.52:9100`       | The Pis are standalone hosts, not cluster nodes        |

`kubernetes-pods` picks up two in-cluster exporters from pod annotations, with no
job of their own: smartctl-exporter on `:9633` and qui on `:9074`. qui's exporter
binds `127.0.0.1` by default, so `QUI__METRICS_HOST=0.0.0.0` is what makes it
scrapable at all; it is deliberately absent from qui's Service, which keeps it off
the ingress and off the network it isn't authenticated on.

### Label conventions (these bite when writing queries)

- **node-exporter** carries `node="k3s-node-02"`. The `pihole` job sets `node` by
  hand in its `static_configs` labels so one dashboard variable spans all five hosts.
- **kubelet** metrics (`kubelet_volume_stats_*`) use `instance="k3s-node-02"` and
  carry **no** `node` label — filter those by `instance`, not `node`.
- `kubelet_volume_stats_*` is scraped by **both** `kubernetes-nodes` and
  `kubernetes-api-servers`, so every PVC appears twice. Pin queries to
  `job="kubernetes-nodes"` or `topk` returns the same volume repeatedly.
- `longhorn_volume_robustness` is reported by **every** longhorn-manager, so each
  volume has ~4 series and only the owning manager's is meaningful (the rest read
  `0`). Deduplicate with `max by (volume) (...)`.
- Community dashboards from grafana.com generally assume the kube-prometheus-stack
  job names (`node-exporter`, `kubelet`, `cadvisor`) and will render "No data" here.
  Prefer extending the custom dashboards below.

## Alerting

Metric rules and Alertmanager routing both live in
`k3s/apps/monitoring/prometheus/values.yaml`. Log-based (LogQL) rules live in
`k3s/apps/monitoring/loki/templates/rules.yaml`, and Loki's ruler sends them to the same
Alertmanager. Every route goes to the single
`default` receiver, which notifies both Telegram and [Pagera](https://app.pagera.eu)
(Alertmanager webhook), so the cadence below applies to both.

### Notification cadence

Routes are evaluated top-down and the **first** match wins, so a specific route
placed above `severity=critical` overrides the critical cadence.

| Route                                               | `repeat_interval` |
| --------------------------------------------------- | ----------------- |
| `NodeDiskPressure` / `NodeDiskCritical`             | 6h                |
| `Disk.*` / `Nvme.*` / `Das.*` at `severity=warning` | 720h (once)       |
| `severity=critical`                                 | 1h                |
| everything else (root)                              | 4h                |

Warning-severity disk alerts get a 30-day interval because they report a physical
condition that stays true until the hardware changes — the DAS pair runs above its
50 °C wear threshold permanently, so a repeat is pure noise. Their criticals still
fall through to the hourly route, which is where a >60 °C reading belongs.

### `repeat_interval` does not bound how often you are paged

Alertmanager flushes a group whenever its **membership** changes, at the next
`group_interval` tick (5m here) — `repeat_interval` only spaces out repeats of an
*unchanged* group. An alert that resolves and re-fires therefore notifies on a 5m
floor no matter how large `repeat_interval` is.

Two consequences:

- **A metric idling near its threshold must have hysteresis in the rule**, not just
  a longer `for:`. A single sample below the threshold resolves the alert outright,
  and `for:` then only delays the re-fire. `DiskTemperatureHigh` wraps its query in
  `max_over_time(...[2h])` for this reason: the alert clears only after a full 2 h
  below 50 °C.
- **Group by the label that distinguishes the instances.** With the default
  `group_by: [alertname, namespace]`, two disks share one group and either one
  flapping re-notifies for both. The warning disk route groups by `device`.

### Alert templates

`{{ range .Alerts }}` iterates firing *and* resolved alerts, so a firing
notification will list alerts that already cleared, and a resolved one repeats
their stale firing text. Iterate `.Alerts.Firing` and `.Alerts.Resolved`
separately instead.

## Dashboards

Custom dashboards are plain JSON under `k3s/apps/monitoring/grafana/dashboards/`.
`templates/dashboards.yaml` globs that directory into a ConfigMap, and
`grafana.dashboardsConfigMaps` mounts it as the `homelab` provider — **adding or
removing a file needs no `values.yaml` change.** The upstream grafana chart is a
`.tgz` dependency, which is why the JSON can't live inside it.

| Dashboard         | UID                | Purpose                                                           |
| ----------------- | ------------------ | ----------------------------------------------------------------- |
| Homelab Overview  | `homelab-overview` | Full-detail cluster + Pi-hole view for a desktop browser          |
| Rack Kiosk        | `rack-kiosk`       | 1280×400 layout for the rack touchscreen                          |
| Pi-hole HA        | `pihole-ha`        | VIP ownership, resolver health, keepalived state                  |
| qui / qBittorrent | `qui-overview`     | Per-instance qBt connection, transfer rate and per-tracker totals |

Community dashboards (node-exporter Full `1860`, Loki Log Explorer `13639`) are
still pulled by `gnetId` under the separate `default` provider.

### Homelab Overview

Rows: Fleet → Scheduling headroom → Host vitals → Storage → Thermals & network →
Top talkers → Pi-hole HA. A `$node` variable filters the host-level rows.

Two panels are worth knowing about:

- **Scheduling headroom** shows CPU/memory *requests* against allocatable, counting
  only Running pods. This is what decides whether another workload fits — it is not
  a usage graph. "Pod slots used" tracks the kubelet's 110-pod-per-node cap, the
  third ceiling that can block scheduling while CPU and memory look free.
- **Pressure stall (PSI)** is the honest contention signal on these boxes.
  k3s-server's load average spikes to 10–20 from thread churn while CPU, iowait and
  PSI stay flat — read PSI, not `node_load1`.

### Rack Kiosk

Sized for the DeskPi 7.84" panel (1280×400) on k3s-node-01 — see below. A `h3` strip
of six stats over three `h7` bar gauges spends the whole ten-row budget, so **new
panels have to replace existing ones** rather than be appended, or they fall below
the fold. No legends or axes: it is read from across the room, and the threshold
colours carry the meaning.

The three gauges (CPU, memory, load per core) cover the same five hosts in the same
row order, so a struggling host reads as a vertical streak. That alignment relies on
Prometheus returning series in a consistent order rather than on anything enforcing
it — `sort_by_label()` would, but it is an experimental function and this server
runs without `--enable-feature=promql-experimental-functions`. If the rows ever
disagree between gauges, that is why.

`HOTTEST` uses `topk(1, node_hwmon_temp_celsius)` with `value_and_name`, so it names
the host it read. NVMe drives count only by their Composite sensor (`temp1`): the
extra `temp2`/`temp3` sensors are internal hotspots with no warning threshold that sit
20–30 °C above Composite, and the drive throttles on Composite alone. `PODS` sets a fixed colour: with no thresholds declared Grafana
falls back to its own base-green/red-at-80 default, which turns a healthy pod count
red.

**`LOAD per core` divides `node_load1` by each host's CPU thread count**, because
cores differ by 5× (node-02 has 20, node-01 has 4) and raw load bars are not
comparable across them. 100% is one runnable-or-blocked task per thread: yellow at
70%, red at 100%. Linux load also counts tasks in uninterruptible disk wait, so
node-02 rises with DAS reads while its CPU sits idle. k3s-server's load average
spikes from thread churn with CPU and PSI flat, so it can show red while idle. PSI —
the honest signal — is only reported on the three k3s nodes, not the Pis, so a PSI
gauge would have two empty rows.

## Rack touchscreen kiosk

The DeskPi 7.84" panel hangs off **k3s-node-01** DP-2. `ansible/kiosk.yaml`
provisions sway running Epiphany against the Rack Kiosk dashboard, as a sandboxed
systemd unit that cannot disturb the k3s workloads sharing the node:

```bash
ansible-playbook -i ansible/inventory.ini ansible/kiosk.yaml
```

### Why these pieces

- **sway, not cage.** cage is the natural fit for a single-app kiosk, but cage
  0.2.1 aborts whenever an input device is present: it sizes the toplevel with
  `wlr_xdg_toplevel_set_size()` before the client's initial commit, which
  wlroots 0.19 asserts on (`surface->initialized`), yielding a 7s crash loop. Not
  a packaging mismatch — 0.2.1 is the release that tracks wlroots 0.19 — and no
  cage setting avoids that path. sway links the same libwlroots and needs six
  lines of config to do the same job.
- **`sway -c`**, so `/etc/sway/config` is never read: `sway.conf` is the entire
  configuration and the kiosk has no default keybindings.
- **`swaymsg exit` ends the session script.** sway does not exit when its client
  does, so without it a dead browser leaves a black screen with the unit still
  active and `Restart=always` never fires.
- **No `TTYPath` / `StandardInput=tty` / `PAMName=login`.** Claiming a VT is the
  logind route to a seat and fails as a non-root user (`Operation not permitted`,
  exit `208/STDIN`). seatd supplies DRM master and input with no controlling
  terminal; `LIBSEAT_BACKEND=seatd` skips libseat's logind probe.
- **Epiphany, not Chromium.** Ubuntu's `chromium` packages are shims for the
  snap, which lands in `/snap/bin` — outside systemd's default `PATH` — and
  snapd's `home` interface won't keep a profile in `/var/lib/kiosk`.
- **`dbus-run-session`**, because Epiphany requires a session bus and there is no
  logind session to supply one.
- **`WEBKIT_DISABLE_COMPOSITING_MODE` / `WEBKIT_DISABLE_DMABUF_RENDERER`** keep
  WebKit off the GPU; software compositing is free at 1280×400 and holds no
  render contexts on a node running cluster workloads.
- **`ask-for-default=false`** via a GSettings override in
  `/usr/share/glib-2.0/schemas/`, compiled by the playbook. It suppresses a "make
  this your default browser?" dialog a keyboard-less panel cannot answer.
  Overriding the shipped default rather than per-user dconf means it survives a
  wiped profile.
- **`ExecStartPre` deletes `session_state.xml`.** Epiphany otherwise reopens every
  tab of the previous run *and* appends the command-line URL, so each restart adds
  another copy of the dashboard and its memory. Doing it here rather than through
  `restore-session-policy` is deliberate — see below.
- **`gtk.css` hides GTK popovers.** The location entry survives `--kiosk-mode` —
  only the header bar is hidden — and it takes focus when the window opens. Empty
  and focused, it pops its completion list, a white card of built-in search
  engines, over the top-left of the dashboard, and nothing on the panel dismisses
  it. Emptying `search-engine-providers` would be tidier, but a stylesheet cannot
  stop the browser starting and the settings below already have. GTK4 CSS has no
  `display: none`, so popovers are driven transparent and to zero size instead.

#### Settings that look right here and are not

Each takes the panel down into a restart loop, because `swaymsg exit` correctly
ends the session when the browser dies. All three were tried on this panel.

| Setting                                     | Failure                                                                                                                     |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `lockdown disable-arbitrary-url`            | gates *all* URL loading, including the address on the command line — `URL loading is locked down.`, then exit               |
| `homepage-url` + `lockdown disable-history` | Epiphany never creates its window — `gtk_window_fullscreen: assertion 'GTK_IS_WINDOW (window)' failed`, then a clean exit 0 |

`restore-session-policy='crashed'` is the subtlest of the three and was the most
expensive. It stops tabs accumulating, which is why it is tempting. It also writes
an empty `session_state.xml`, and after any abnormal exit it *restores* that empty
session instead of opening the command-line URL — producing no window, which reads
as another crash. The loop is self-sustaining, and reverting the setting does not
clear it because the empty session file persists. Recovery needs the profile
deleted:

```bash
ssh k3s-node-01 'sudo rm -rf /var/lib/kiosk/.local/share/epiphany /var/lib/kiosk/.config/epiphany \
  && sudo systemctl restart kiosk'
```

### `--kiosk-mode` must be the only mode flag

`--kiosk-mode` removes the browser chrome: it hides the header bar
(`gtk_widget_set_visible (window->header_bar, FALSE)`) and disables the context
menu, so a long press can't summon one. `ephy-main.c` picks the shell mode from
an if/else-if chain:

```c
} else if (application_mode) { mode = EPHY_EMBED_SHELL_MODE_APPLICATION;
} else if (profile_directory) { mode = EPHY_EMBED_SHELL_MODE_STANDALONE;
} else if (kiosk_mode)       { mode = EPHY_EMBED_SHELL_MODE_KIOSK;
```

`kiosk_mode` is last, so `--application-mode` or `--profile` alongside it
silently wins and the chrome returns, with nothing logged. `--profile` is
unnecessary regardless: `HOME` is `/var/lib/kiosk`, so the profile lands in
`/var/lib/kiosk/.config/epiphany` — delete that to reset a wedged session.

The option is version-gated: absent in Epiphany 46.x (Ubuntu 24.04), present in
49.x (26.04). Check `epiphany --help` before moving the panel to an older node.

### Touch input

The digitizer is a plain USB HID device (`wch.cn TouchScreen`), so the kernel
binds `usbhid` at plug-in. No calibration and no touch-to-output mapping, since
sway drives a single output.

Two settings are easy to get silently wrong, both producing the same symptom — a
correctly rendered dashboard that ignores every tap:

- **Don't set `WLR_BACKENDS`.** Naming any backend replaces wlroots'
  autodetection rather than narrowing it, so `drm` alone brings up the display
  with zero input devices and logs no error. Autodetection picks DRM + libinput.
- **`DeviceAllow` needs `char-input`, not `/dev/input`.** A `DeviceAllow` naming
  a directory is accepted then ignored, while still flipping `DevicePolicy=auto`
  into closed. Use the `/proc/devices` subsystem names.

There is no idle blanking: the panel is a display, not something anyone walks up
to, so it stays lit whenever it is inside the ON window below. Its rest comes from
the overnight schedule instead.

```bash
ssh k3s-node-01 'grep -A4 -i touch /proc/bus/input/devices'       # kernel
ssh k3s-node-01 'sudo journalctl -u kiosk -b | grep -i libinput'  # compositor
```

If the panel shows a bare Ubuntu console, sway isn't running — nothing holds the
display, so tty1 shows through. Check `journalctl -u kiosk -n 30`.

Grafana has `auth.anonymous` enabled with the **Viewer** role: the panel has no
keyboard, so an unattended browser cannot complete a login. Grafana is reachable
only over split-DNS and Tailscale. Setting `enabled: false` in
`grafana/values.yaml` restores the login requirement and blanks the kiosk.

To point the panel at something else, change `kiosk_url` in `ansible/kiosk.yaml`
and re-run the play.

### Picking up a dashboard change

Grafana's `refresh=1m` re-runs the panel *queries*; it does not re-fetch the
dashboard definition, so a layout or panel change never appears on a page that is
already open. Once ArgoCD has synced the ConfigMap and Grafana's provisioner has
re-read it, reload the browser by restarting the unit:

```bash
ssh k3s-node-01 sudo systemctl restart kiosk
```

### Overnight blanking

The panel powers off 22:00–06:00 local time, driven by `kiosk-display@off.timer`
and `kiosk-display@on.timer` around a shared `kiosk-display@.service`. Times come
from `kiosk_wake_at` / `kiosk_blank_hours` in the playbook.

Two things make this work that aren't obvious:

- **Every `OnCalendar` carries an explicit `Europe/Stockholm` suffix**, pinning
  the times to local wall-clock regardless of the node's own timezone. Keep the
  suffix on any new timer rather than leaning on the node zone; verify with
  `systemd-analyze calendar "*-*-* 22:00:00 Europe/Stockholm"`.
- **The off timer re-fires hourly** through the window rather than once at 22:00.
  `kiosk.service` has `Restart=always` and a fresh sway session comes up with the
  output powered on, so hourly means the panel self-corrects within the hour
  instead of staying lit until morning.

To override the schedule manually:

```bash
ssh k3s-node-01 sudo systemctl start kiosk-display@on    # or @off
```

The custom `homelab-kiosk` app is unmaintained and unrelated to this panel; it
remains deployed at [`kiosk.m6o.dev`](https://kiosk.m6o.dev).
