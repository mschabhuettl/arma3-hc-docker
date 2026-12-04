# Changelog

## Unreleased

### Fixed

- The client is now restarted when `arma3server` exits by itself. Before, the log monitor kept waiting and the
  client stayed down until the container was restarted by hand.
- `docker stop` now stops a client within a few seconds with exit code 0. Before, the script ignored SIGTERM and
  Docker had to kill it after the timeout.
- The updater script now lives in `/scripts`. Before, it was stored in `/arma3`, where the `arma3_data` volume kept
  the copy from the first image ever used, so script updates never reached existing installations.
- An empty `ARMA_MODS` no longer writes a blank `workshop_download_item` line; spaces and empty entries in
  `ARMA_MODS` are ignored by both images.
- SteamCMD failures are reported with their exit code instead of ending the updater silently.

### Changed

- Both images run as the unprivileged user `arma3` (uid 1000) instead of root. On start, the entrypoint changes the
  ownership of `/arma3`, `/logs` and `/home/arma3` to `arma3` if needed, then drops privileges. Bind-mounted host
  directories are changed to uid 1000 as well.
- The base image is pinned to `ubuntu:24.04` instead of `ubuntu:latest`. The updater no longer installs
  `software-properties-common`, and both images drop the apt lists.
- The Steam password is passed to SteamCMD through a temporary file, not on the command line.
- The lowercase mod tree in `/arma3/mods` is updated in place instead of being deleted and rebuilt on every run.
  Links whose source file is gone are removed; other files in `/arma3/mods` are left alone.
- The client output is still written to `/logs/<name>.log`, which is now rotated to `<name>.log.1` at 10 MiB.
- `HC_RESTART_DELAY` now works (default 10 seconds). It was documented before but had no effect.
- Both compose files no longer bind-mount `arma3_hc_config.env` and no longer set `command:`. Neither had an effect:
  the arguments were ignored by the scripts and the variables came from `env_file`. The client settings are defined
  once, and `docker-compose.custom-build.yml` extends `docker-compose.yml`.
- CI: current action versions, lint (ShellCheck, Hadolint, actionlint, compose config) and container tests before
  the build, no image push for pull requests, GitHub Actions build cache, version tags for `v*` git tags.
  Pushes to `release/*` branches no longer publish images.

### Added

- `docker compose run --rm updater login` logs in to Steam interactively (password and Steam Guard code) and keeps
  the session in the new `arma3_steam` volume. `STEAM_PASS` can then be left empty.
- `HC_IDLE_TIMEOUT` restarts a client that printed nothing for the given number of seconds (off by default).
- A health check for the client image.
- Container tests with stub `arma3server` and `steamcmd` binaries (`tests/run.sh`).

### Removed

- `HC_LOG_LEVEL` from the example environment file. It was never used.

### Upgrading

Existing compose files, environment files, volume names and image names keep working. Recommended steps:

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
4. The old `/arma3/start_updater.sh` and `/arma3/arma3_update_script.txt` in the `arma3_data` volume are no longer
   used and can be deleted.
