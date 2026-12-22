# An app that is not exposed

Decided 2026-12-22, with the automatic import of singles (`ansible/playbooks/apps/beets/`).

The `homelab-app` role has a switch, `homelab_app_exposed` (default `true`). With `false`, the app's main service keeps everything else the role gives it (the Traefik network, `cpu_shares`, `restart`, `container_name`, the monitoring labels) and gets `traefik.enable: "false"` instead of a router and a service: no `<name>.<domain>` leads to it. `homelab_app_internal_port` and `homelab_app_apps_domain` are then not needed. beets is the first app to use it.

Why: the role always exposed the main service, and beets has nothing to look at. Its image runs a web UI (`beet web`, port 8337) that cannot be turned off; it is left running, unreachable from outside docker: no published port, no route. It gets no Homepage entry either.

Why it stays on the Traefik network: that network is how the apps reach each other by container name. beets calls slskd (`http://slskd-vpn-client-1:5030`, gluetun's container, whose network slskd shares) and Navidrome (`http://navidrome:4533`) over it.

Why a switch in the role, and not a playbook outside it (as the VPN watchdog is): beets needs the rest of the role, its volume, its daily backup and its restore.

The default keeps every existing app as it was: `ansible/test/check_app_exposure.sh` compares the patch of an exposed app, byte for byte, with the one the role rendered before the switch existed, and checks what the patch of an app that is not exposed holds.
