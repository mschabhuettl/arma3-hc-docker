# Arma 3 Headless Client Docker Images

Docker images to run one or more Arma 3 headless clients (HCs) next to an Arma 3 server, so AI and scripts can be
offloaded from the server.

Two images are built from this repository and published on Docker Hub and GHCR:

| Image | Purpose |
|-------|---------|
| `mschabhuettl/arma3-hc-docker-updater` | Installs and updates the Arma 3 Dedicated Server files and workshop mods with SteamCMD, then exits. |
| `mschabhuettl/arma3-hc-docker-client` | Runs `arma3server -client` and restarts it whenever it stops or reports a connection problem. |

The same images are available as `ghcr.io/mschabhuettl/arma3-hc-docker-updater` and
`ghcr.io/mschabhuettl/arma3-hc-docker-client`.

## How it works

- The updater downloads app 233780 (Arma 3 Dedicated Server) and every mod listed in `ARMA_MODS` into the
  `arma3_data` volume. The Linux server needs lowercase file names, so it then mirrors each mod as
  `/arma3/mods/@<id>` with lowercase paths, using symlinks to the downloaded files. Only missing or outdated links
  are changed on later runs.
- Each client container starts `/arma3/arma3server` as a headless client with a unique name
  (`HC_NAME_PREFIX` plus a random ID). The client is restarted after `HC_RESTART_DELAY` seconds when:
  - the process exits for any reason,
  - its output contains `kicked`, `authentication failed`, `Invalid ticket` or `not responding`,
  - it printed nothing for `HC_IDLE_TIMEOUT` seconds (off by default).
- `docker stop` stops the client cleanly: SIGTERM first, SIGKILL after 5 seconds.
- Both images run their processes as the unprivileged user `arma3` (uid 1000). The container starts as root only to
  fix the ownership of its volumes and then drops privileges.

## Quick start

Requirements: Docker with the Compose plugin, and a Steam account that owns Arma 3. Anonymous Steam login cannot
download the server files ("No subscription").

1. Clone the repository:

   ```bash
   git clone https://github.com/mschabhuettl/arma3-hc-docker.git
   cd arma3-hc-docker
   ```

2. Edit `arma3_hc_config.env`: Steam user, server address, port, password and mods.

3. Log in to Steam once (see [Steam login and Steam Guard](#steam-login-and-steam-guard)):

   ```bash
   docker compose run --rm updater login
   ```

4. Download the server files and mods:

   ```bash
   docker compose up updater
   ```

5. Start the headless clients:

   ```bash
   docker compose up -d arma3-client-0 arma3-client-1
   ```

Remember to allow the headless clients on the server side, for example with `headlessClients[]` and
`localClient[]` in `server.cfg`, and to place headless client slots in your missions.

## Steam login and Steam Guard

SteamCMD can cache a login session, which avoids both a stored password and Steam Guard prompts on every update:

```bash
docker compose run --rm updater login
```

SteamCMD asks for the password and, if the account uses Steam Guard, for the code from the e-mail or the mobile
app. The session is stored in the `arma3_steam` volume (the home directory of the `arma3` user). Afterwards
`STEAM_PASS` can be left empty in `arma3_hc_config.env` and the updater logs in with the cached session. If the
cached session expires, the updater fails with a hint; run the login command again.

If `STEAM_PASS` is set, the updater passes it to SteamCMD through a temporary script file that is readable only by
the container user, never on a command line. Steam Guard codes cannot be entered non-interactively, so accounts
with Steam Guard need the cached login. The password must not contain double quotes.

## Updating

Pull new images, update the game files and mods, then restart the clients so they load the new files:

```bash
docker compose pull
docker compose up updater
docker compose restart arma3-client-0 arma3-client-1
```

## Configuration

All settings are environment variables, read from `arma3_hc_config.env` through `env_file`.

| Variable | Used by | Description | Default |
|----------|---------|-------------|---------|
| `STEAM_USER` | updater | Steam user name. Required. | none |
| `STEAM_PASS` | updater | Steam password. Optional once a cached login exists. | none |
| `ARMA_HOST` | client | IP address or host name of the Arma 3 server. | `127.0.0.1` |
| `ARMA_PORT` | client | Port of the Arma 3 server. | `2302` |
| `ARMA_PASS` | client | Server password. | empty |
| `ARMA_MODS` | both | Workshop IDs separated by semicolons, e.g. `450814997;463939057`. Loaded as `-mod=mods/@<id>;...`. | none |
| `HC_NAME_PREFIX` | client | Prefix for the client name; a random 8 character ID is appended. | `arma3_hc_` |
| `HC_CPU_COUNT` | client | Passed as `-cpuCount`. | not set |
| `HC_EX_THREADS` | client | Passed as `-exThreads`. | not set |
| `HC_ADDITIONAL_PARAMS` | client | Extra `arma3server` parameters, separated by spaces. The example file sets `-nosplash -world=empty -nosound`. | empty |
| `HC_RESTART_DELAY` | client | Seconds to wait before restarting a stopped client. | `10` |
| `HC_IDLE_TIMEOUT` | client | Restart the client after this many seconds without any output. `0` disables it. Only enable it if your client logs regularly. | `0` |

## Volumes

| Volume | Mounted at | Content |
|--------|------------|---------|
| `arma3_data` | `/arma3` | Arma 3 Dedicated Server files |
| `arma3_mods` | `/arma3/steamapps/workshop/content/107410` | Downloaded workshop mods |
| `arma3_mods_dir` | `/arma3/mods` | Lowercase mod tree used by the clients |
| `arma3_logs` | `/logs` | Client logs (clients only) |
| `arma3_steam` | `/home/arma3` | SteamCMD and the cached Steam login (updater only) |

## Running more headless clients

`docker-compose.yml` defines the shared client settings once (`x-client`). To add a client, add a service with a
new number:

```yaml
  arma3-client-2:
    <<: *client
    container_name: arma3-client-2
```

Then start it with `docker compose up -d arma3-client-2`. Each headless client needs enough CPU and memory of its
own, and the server must accept the additional connection.

## Logs

The client output goes to `docker logs <container>` and to `/logs/<name>.log` in the `arma3_logs` volume. A log file
is rotated to `<name>.log.1` when it reaches 10 MiB, so each client keeps at most about 20 MiB. Every container
start uses a new name and therefore a new file; remove old files from the volume when you no longer need them.

Docker's own log storage is configured in the Docker daemon. Consider limiting it, for example with the
`max-size` and `max-file` options of the `json-file` or `local` logging driver.

The client image has a health check that reports whether `arma3server` is currently running
(`docker ps` shows `healthy` or `unhealthy`).

## Building the images yourself

`docker-compose.custom-build.yml` uses the same services, but builds the images from this checkout and tags them
as `arma3-hc-docker-updater:local` and `arma3-hc-docker-client:local`:

```bash
docker compose -f docker-compose.custom-build.yml build
docker compose -f docker-compose.custom-build.yml run --rm updater login
docker compose -f docker-compose.custom-build.yml up updater
docker compose -f docker-compose.custom-build.yml up -d arma3-client-0 arma3-client-1
```

## Upgrading from older versions

Existing `docker-compose.yml` files and environment files keep working. See [CHANGELOG.md](CHANGELOG.md) for the
details. In short:

- The first start of a new image changes the ownership of the existing volumes to the `arma3` user. With large
  installations this can take a while once.
- The `command:` lines and the bind mount of `arma3_hc_config.env` are no longer needed. Old compose files that still
  contain them work, the arguments are ignored.
- Add the `arma3_steam` volume to the updater (see `docker-compose.yml`) to keep the Steam login between runs.

## Image tags

| Tag | Source |
|-----|--------|
| `latest` | Latest commit on `main` |
| `<commit sha>` | A specific commit on `main` |
| `x.y.z`, `x.y`, `x` | Release tags `vx.y.z` |

## Development

```bash
shellcheck ./*.sh tests/*.sh tests/stubs/*
hadolint Dockerfile.client Dockerfile.updater
actionlint
docker compose -f docker-compose.yml config -q
docker compose -f docker-compose.custom-build.yml config -q
tests/run.sh
```

`tests/run.sh` builds both images and tests the scripts in containers with stub versions of `arma3server` and
`steamcmd`, so no Steam account or game files are needed. CI runs the same checks on every push and pull request
and publishes images only from `main` and release tags.

## License

MIT, see [LICENSE](LICENSE).

## Acknowledgments

Thanks to [Dan Albert](https://github.com/DanAlbert) for the original Arma 3 headless client Docker image this
project builds on.
