# Changelog

Releases are tagged `vX.Y.Z` and published as image tags `X.Y.Z`, `X.Y` and `X`. The first number changes when
an update needs action on your side.

## 2.0.0

The first release with a version number. The images published until November 2024 had none and count as 1.x.
This is a new major version because the containers no longer run as root and take over the ownership of their
volumes, and because the updater now reports failed mod downloads as an error. Everything under
[Upgrading](#upgrading-from-the-2024-images) is what you have to do.

### Fixed

- The updater fails when a mod could not be downloaded. SteamCMD ends with exit code 0 in that case, so the updater
  reported success while mods were missing. It now names the failed workshop IDs, still prepares the mods that
  worked and exits with code 1.
- The updater cannot hang on a password or Steam Guard question any more. SteamCMD gets no input during an update
  and fails instead.
- An invalid `HC_RESTART_DELAY` or `HC_IDLE_TIMEOUT` made the client restart in a tight loop or print shell errors.
  The default is used now, with a warning.

- The client is now restarted when `arma3server` exits by itself. Before, the log monitor kept waiting and the
  client stayed down until the container was restarted by hand.
- `docker stop` now stops a client within a few seconds with exit code 0. Before, the script ignored SIGTERM and
  Docker had to kill it after the timeout.
- The updater script now lives in `/scripts`. Before, it was stored in `/arma3`, where the `arma3_data` volume kept
  the copy from the first image ever used, so script updates never reached existing installations.
- An empty `ARMA_MODS` no longer writes a blank `workshop_download_item` line; spaces and empty entries in
  `ARMA_MODS` are ignored by both images.
- SteamCMD failures are reported with their exit code instead of ending the updater silently, and with the likely
  cause: wrong password, Steam Guard, no saved login, an account without Arma 3, too many login attempts.
- What `arma3server` prints while it shuts down is kept in the logs.
- The documented update commands used `docker compose restart`, which keeps running the old image. See the README
  for the corrected commands.

### Changed

- Both images run as the unprivileged user `arma3` (uid 1000) instead of root. On start, the entrypoint changes the
  ownership of `/arma3`, `/logs` and `/home/arma3` to `arma3` if needed, then drops privileges. Bind-mounted host
  directories are changed to uid 1000 as well.
- The base image is pinned to `ubuntu:24.04` instead of `ubuntu:latest`. The updater no longer installs
  `software-properties-common`, and both images drop the apt lists. Pending Ubuntu package updates are installed
  during the build.
- The Steam password is passed to SteamCMD through a temporary file, not on the command line.
- The lowercase mod tree in `/arma3/mods` is updated in place instead of being deleted and rebuilt on every run.
  Links whose source file is gone are removed; other files in `/arma3/mods` are left alone.
- The client output is still written to `/logs/<name>.log`, which is now rotated to `<name>.log.1` at 10 MiB.
- `HC_RESTART_DELAY` now works (default 10 seconds). It was documented before but had no effect.
- Both compose files no longer bind-mount `arma3_hc_config.env` and no longer set `command:`. Neither had an effect:
  the arguments were ignored by the scripts and the variables came from `env_file`. The client settings are defined
  once per file.
- `ARMA_MODS` entries that are not numeric workshop IDs are no longer sent to SteamCMD. The updater skips them with
  a warning; the clients still load them from `/arma3/mods/@<entry>`.
- The example `arma3_hc_config.env` has an empty `STEAM_PASS` and a numeric `ARMA_MODS` example.
- `latest` is rebuilt every Monday with the current Ubuntu packages, also without a commit. Version tags and commit
  SHA tags are never rebuilt.
- CI: lint (ShellCheck, Hadolint, actionlint, compose config), container tests and a vulnerability report for the
  images before anything is published; no image push for pull requests; version tags for `v*` git tags; Docker Hub
  and GHCR are published independently of each other. Pushes to `release/*` branches no longer publish images.

### Added

- `docker compose run --rm updater login` logs in to Steam interactively (password and Steam Guard code) and keeps
  the session in the new `arma3_steam` volume. `STEAM_PASS` can then be left empty.
- `HC_IDLE_TIMEOUT` restarts a client that printed nothing for the given number of seconds (off by default).
- A health check for the client image.
- Image tags for releases, and `ARMA3_HC_TAG` to select the tag in `docker-compose.yml` (default `latest`).
- The client warns at start when a mod directory from `ARMA_MODS` does not exist.
- Container tests with stand-ins for `arma3server` and `steamcmd` (`tests/run.sh`), including a full
  `docker compose` run.
- README sections on Steam Guard, versions, several clients, troubleshooting and migration; a bug report form.

### Removed

- `HC_LOG_LEVEL` from the example environment file. It was never used.

### Upgrading from the 2024 images

Existing compose files, environment files, volume names and image names keep working. If you use `latest`, you
have been running most of this version since 2026-12-04. Things to know:

- Scripts that run the updater and check its exit code now see a failure when a mod download failed.
- `git pull` in a checkout with an edited `arma3_hc_config.env` stops with a conflict warning, because the example
  file changed. Keep your file (`git stash`, `git pull`, `git stash pop`) and compare it with the new example.
- To go back, use the image tag `f328fe2755b8fdff6c0a628f1093e47925c9dcb9`, the last build from 2024.

Recommended steps:

1. Update your compose file from `docker-compose.yml` in this repository, or at least add the `arma3_steam` volume
   to the updater service and the `volumes:` list:

   ```yaml
   services:
     updater:
       volumes:
         - arma3_steam:/home/arma3
   volumes:
     arma3_steam:
   ```

2. `docker compose pull`, then `docker compose run --rm updater login` once.
3. Expect the first updater run to take longer while the ownership of the existing files is changed.
4. Start the clients again with `docker compose up -d --force-recreate arma3-client-0 arma3-client-1`.
5. Optional: pin the version with `ARMA3_HC_TAG=2` in a `.env` file next to `docker-compose.yml`.
6. The old `/arma3/start_updater.sh` and `/arma3/arma3_update_script.txt` in the `arma3_data` volume are no longer
   used and can be deleted.
