# Devbox

`pi-devbox` (10.10.50.100) is a Raspberry Pi 5 running Raspberry Pi OS Lite (64-bit), powered by the official PoE HAT. It runs coding agents in [herdr-core](https://github.com/herdrdev/herdr-core), which the [Herdr](https://herdr.dev) desktop and phone apps connect to over SSH.

> Full hardware specs: [docs/hardware.md](../docs/hardware.md)

| Component   | Source                                                 | Updates                                         |
| ----------- | ------------------------------------------------------ | ----------------------------------------------- |
| herdr-core  | `releases.herdr.dev` installer, in `~/.local/bin`      | Herdr app, or `hc machine update pi-devbox`     |
| Claude Code | `claude-code` from Anthropic's apt repository (stable) | `sudo apt update && sudo apt upgrade` on the Pi |
| GitHub CLI  | `gh` from GitHub's apt repository                      | `sudo apt update && sudo apt upgrade` on the Pi |
| git         | Debian                                                 | unattended-upgrades                             |

herdr-core has no unit file: the first client to connect starts it as a systemd user service. Agents keep running when the apps close or SSH drops. A reboot ends them: spaces, tabs and panes come back with a shell in the same folder, and `claude --resume` reopens a conversation.

## Setup

1. **Secrets**: create `ansible/devbox/devbox.sops.yaml` with `sops`:

   ```yaml
   devbox_ssh_private_key: |
     -----BEGIN OPENSSH PRIVATE KEY-----
     ...
     -----END OPENSSH PRIVATE KEY-----
   devbox_github_token: github_pat_...
   ```

   - `devbox_ssh_private_key`: OpenSSH format, without a passphrase. Its public key is on GitHub as both an **Authentication Key** and a **Signing Key**. Commits are authored and signed as `m6o devbox <devbox@m6o.dev>`, which has to be a verified email on the same GitHub account for them to count as verified.
   - `devbox_github_token`: a [fine-grained token](https://github.com/settings/personal-access-tokens/new) limited to selected repositories, with **Pull requests** read and write and **Contents** read-only. Merging a pull request needs **Contents** write, so `gh` can manage pull requests but not merge them.

2. **Playbooks**, from the repo root:

   ```bash
   ansible-playbook -i ansible/inventory.ini ansible/bootstrap.yaml --limit pi-devbox
   ansible-playbook -i ansible/inventory.ini ansible/devbox.yaml
   ```

   The devbox playbook never reboots the host. When the boot config changes it prints a reminder; reboot manually when no agents are running.

3. **Claude login**, once, following the link it prints in any browser:

   ```bash
   ssh -t pi-devbox claude
   ```

4. **Desktop app**, from a workstation with Herdr installed:

   ```bash
   hc machine add pi-devbox
   ```

   `pi-devbox` is the alias in [`.config/ssh.config`](../.config/ssh.config).

5. **Phone app**: add `m8hl@10.10.50.100`. The address works at home and over Tailscale, through the [subnet route](../docs/tailscale.md#subnet-routing).

## Host settings

| Setting            | Where                    | Why                                       |
| ------------------ | ------------------------ | ----------------------------------------- |
| WiFi disabled      | `dtoverlay=disable-wifi` | Wired over PoE, radio unused              |
| Bluetooth disabled | `dtoverlay=disable-bt`   | Unused; `bluetooth.service` also disabled |
