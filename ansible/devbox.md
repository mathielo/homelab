# Devbox

`devbox` (10.10.50.100, 100.100.50.100 on Tailscale) is a Raspberry Pi 5 running Raspberry Pi OS Lite (64-bit), powered by the official PoE HAT. It runs coding agents in [herdr-core](https://github.com/herdrdev/herdr-core), which the [Herdr](https://herdr.dev) desktop and phone apps connect to over SSH.

> Full hardware specs: [docs/hardware.md](../docs/hardware.md)

| Component                | Source                                                              | Updates                                         |
| ------------------------ | ------------------------------------------------------------------- | ----------------------------------------------- |
| herdr-core               | `releases.herdr.dev` installer, in `~/.local/bin`                   | Herdr app, or `hc machine update devbox`        |
| Claude Code, GitHub CLI  | Vendor apt repositories                                             | `sudo apt update && sudo apt upgrade` on the Pi |
| kubectl                  | `pkgs.k8s.io` apt repository, at the minor version of `k3s_version` | `sudo apt update && sudo apt upgrade` on the Pi |
| Helm, k9s, yq            | GitHub and `get.helm.sh` releases, pinned in `devbox.yaml`          | Renovate, then the playbook                     |
| Ansible, Docker, git, jq | Debian                                                              | unattended-upgrades                             |

herdr-core has no unit file: the first client to connect starts it as a systemd user service. Agents keep running when the apps close or SSH drops. A reboot ends them: spaces, tabs and panes come back with a shell in the same folder, and `claude --resume` reopens a conversation.

## Cluster access

[`k3s/apps/devbox/`](../k3s/apps/devbox/), synced by the `devbox` Argo CD app, creates the `devbox-reader` ServiceAccount. It can read workloads, logs, metrics and custom resources, and query Prometheus and Loki through the API server. It has no access to Secrets or `exec`, and no write access.

## Setup

1. **Secrets**: create `ansible/devbox/devbox.sops.yaml` with `sops`:

   ```yaml
   devbox_ssh_private_key: |
     -----BEGIN OPENSSH PRIVATE KEY-----
     ...
     -----END OPENSSH PRIVATE KEY-----
   devbox_github_token: github_pat_...
   devbox_kube_token: eyJ...
   ```

   - `devbox_ssh_private_key`: OpenSSH format, without a passphrase. Its public key is on GitHub as both an **Authentication Key** and a **Signing Key**. Commits are authored and signed as `m6o devbox <devbox@m6o.dev>`, which has to be a verified email on the same GitHub account for them to count as verified.
   - `devbox_github_token`: a [fine-grained token](https://github.com/settings/personal-access-tokens/new) limited to selected repositories, with **Pull requests** and **Contents** read and write, and **Issues** read-only. **Contents** write is what allows merging.
   - `devbox_kube_token`: the ServiceAccount token, available once Argo CD has synced the `devbox` app:

     ```bash
     kubectl -n devbox get secret devbox-reader-token -o jsonpath='{.data.token}' | base64 -d
     ```

2. **Bootstrap**, from the repo root:

   ```bash
   ansible-playbook -i ansible/inventory.ini ansible/bootstrap.yaml --limit devbox
   ```

3. **Tailscale**, with a valid [auth key](../docs/tailscale.md#setup):

   ```bash
   ansible-playbook -i ansible/inventory.ini ansible/tailscale.yaml --limit devbox
   ```

   In the **Tailscale admin console**, open the machine's settings, set its address to `100.100.50.100` and disable key expiry.

4. **Devbox playbook**:

   ```bash
   ansible-playbook -i ansible/inventory.ini ansible/devbox.yaml
   ```

   It never reboots the host. When the boot config changes it prints a reminder; reboot manually when no agents are running. Reboot after the first run as well, so that herdr-core picks up the `docker` group.

5. **Claude login**, once, following the link it prints in any browser:

   ```bash
   ssh -t devbox claude
   ```

6. **Desktop app**, from a workstation with Herdr installed:

   ```bash
   hc machine add devbox
   ```

   `devbox` is the alias in [`.config/ssh.config`](../.config/ssh.config).

7. **Phone app**: add `m8hl@100.100.50.100`, with Tailscale connected on the phone.

## Host settings

| Setting            | Where                    | Why                                       |
| ------------------ | ------------------------ | ----------------------------------------- |
| WiFi disabled      | `dtoverlay=disable-wifi` | Wired over PoE, radio unused              |
| Bluetooth disabled | `dtoverlay=disable-bt`   | Unused; `bluetooth.service` also disabled |
