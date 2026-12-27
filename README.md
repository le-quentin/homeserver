# Quentin's Homeserver

<p><img alt="gitleaks badge" src="https://img.shields.io/badge/protected%20by-gitleaks-blue"></p>

This is a long living DIY homeserver project that I build over the years in my spare time. My end goal is to replace most of my third-party cloud dependencies (Spotify, Netflix, Newsfeeds...) by self-hosted, open source alternatives. I'd also like to try some smart home solutions.

This is the IaC repository for said homeserver, currently using:
- Terraform for infrastructure provisioning (actually, its 100% open source fork OpenTofu)
- Ansible for infrastructure deployment and setup
- [git-crypt](https://github.com/AGWA/git-crypt) for secrets encryption
- [gitleaks](https://github.com/gitleaks/gitleaks) to detect secrets possibly slipping through the net

Requirements:
- Install git-crypt
- Make sure you have the GPG key in your keyring (passwords are encrypted via git-crypt)
- Install [mise](https://mise.jdx.dev/installing-mise.html) for dependencies management
- To run the checks (`ansible/test/run_all.sh`): `jq` and docker on the controller

Unlock the repository's secrets with:

```sh
git-crypt unlock
```

Install tools with mise:
```sh
mise install
```

Install Ansible with pip:
```sh
pip install -r requirements.txt
```

## Initial setup

Install ProxmoxVE on the host.

### Disabling IPv6 (reduce attack surface)

SSH into it and edit grub:
```sh
vi /etc/default/grub
```
Add `ipv6.disable=1` to the end of `GRUB_CMDLINE_LINUX_DEFAULT` and `GRUB_CMDLINE_LINUX` line. Don't change the other values at those lines.

```sh
update-grub
```

Then reboot. Check ipv6 addresses are not shown anymore with `ip a`.

### Scheduled reboots

Experience shown that after many months of continuously running, some stuff might start breaking. It's easier to just schedule reboots, monthly should be enough, i.e. add this to `crontab -e`:

```sh
# reboot monthly on 1st Monday at 3 AM
0 3 1-7 * 1 /sbin/reboot
```

### External disk mounting (hard to do with terraform)

- mount the media external disk under /mnt/toshibausb
- add the disk uuid (c36cbb4b-35c2-4688-86bb-9faf55208a03 currently) to fstab:
```
UUID=c36cbb4b-35c2-4688-86bb-9faf55208a03 /mnt/toshibausb ext4 defaults,noatime 0 2
```

## Provisioning

i.e. in staging

```sh
cd terraform/staging/downloads
tofu init
tofu apply
cd ../networking
tofu init
tofu apply
cd ../dns
tofu init
tofu apply
...
```

## Deployment

Then, install the dependencies and run the overall playbook:
```sh
cd ansible
ansible-galaxy install -r requirements.yaml
ansible-playbook -i inventories/prod playbooks/all.yaml --check --diff # optional dry run
ansible-playbook -i inventories/prod playbooks/all.yaml
```

A single app can be deployed the same way with its own playbook, e.g. `playbooks/apps/qbittorrent/main.yaml`.
Shared variables come from the inventory (`group_vars/all/shared.yaml`, a symlink to `playbooks/group_vars/all.yaml`):
don't pass that file with `-e`, extra vars would override host vars such as `apps_root`.

If there are errors, debug will be easier with the -v(erbose) option.

## TODO

- [x] Check what happens on vpn disconnect inside qbittorrent sidecar container (is IP leaking https://ipleak.net/#bittorrent ?)
- [ ] Run whole servarr stack through gluetun vpn
- [x] Avoid being firewalled in qbittorrent by handling port redirection to proton vpn (https://github.com/qdm12/gluetun/discussions/2686 ?)
- [x] Make restic backups safer : don't overwrite the distant repository if one exists, error instead
- [x] Cockpit ?
- [x] Setup the Home-Assistant recorder, to control what's stored for how long
- [ ] Use Packer to produce base linux image with Docker and initial setup => save a lot of time on deploy from scratch
- [ ] Host a docker registry somewhere? Would save some more time on deploys from scratch
- [ ] Logstash for log aggregation and Kibana for reading logs in web UI
- [ ] Delete `ansible/playbooks/slsk_batchdl.yaml` (and its import in `apps_host.yaml`) once it has removed slsk-batchdl from apps_vm
- [ ] Delete `ansible/playbooks/lidarr_plugins.yaml` (and its import in `apps_host.yaml`) once it has removed lidarr-plugins from apps_vm
- [ ] slskd reads `vpn_countries` from the `torrent` group: give each VPN app its own variable (hidden cross-group coupling, like the shared VPN key had)
- [ ] qbittorrent's compose mounts an unused `{{ homelab_app_target_root_dir }}/wg0.conf`
- [ ] `apps_root` means the local playbooks path in `group_vars/all` and `/srv/apps` on apps_vm (`host_vars`): rename the remote one (e.g. `apps_target_root`) and update its uses (z2m, home-assistant, qbittorrent)
- [ ] The Vagrant `test` inventory used by `test/run_all.sh` is stale (old group names, `apps_vm` without `ansible_host`): it deploys nearly nothing
- [ ] Remove the obsolete `version` attribute from Traefik's compose
- And many more things I'll list soon

