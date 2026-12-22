Role Name
=========

An opinionated role to deploy a simple in my homelab setting. Used to easily install and manage new apps.

Requirements
------------

None.

Role Variables
--------------

- `homelab_app_exposed` (default `true`): whether Traefik routes `<name>.<homelab_app_apps_domain>` to the port `homelab_app_internal_port` of the app's main service. When `false`, the main service stays on the Traefik network (to reach the other apps by their container name, and be reached by them) with `traefik.enable: "false"` and no router nor service label, and `homelab_app_internal_port` and `homelab_app_apps_domain` are not needed. For an app with nothing to look at, such as `playbooks/apps/beets`. Checked by `test/check_app_exposure.sh`.

Dependencies
------------

None.

Example Playbook
----------------

    - name: "Deploy qbittorrent"
      hosts: servarr
      roles:
        - homelab-app
      vars:
        homelab_app_name: qbittorrent
        homelab_app_cpus: 1.5
        homelab_app_traefik_network: traefik
        homelab_app_apps_domain: "{{ homeserver_domain }}"
        homelab_app_internal_port: 8080
        homelab_app_compose_template: "resources/qbittorrent/compose.yml.j2"
        homelab_app_volume_names:
          - config
        homelab_app_backups:
          - volume: config
            cron: "35 6 * * *"
            # Optional: paths not to back up, relative to the root of the volume
            exclude:
              - logs

License
-------

MIT

Author Information
------------------

Quentin Bonnet, software engineer, Q.Bonnet Software&IT ([website](https://bonnet.software)).
