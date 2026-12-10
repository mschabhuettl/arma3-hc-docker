# Arma 3 Headless Client Docker Images

Docker images to run one or more Arma 3 headless clients (HCs) next to an Arma 3 server, so AI and scripts can be
offloaded from the server.

Two images are built from this repository and published on Docker Hub:

| Image | Purpose |
|-------|---------|
| `mschabhuettl/arma3-hc-docker-updater` | Installs and updates the Arma 3 Dedicated Server files and workshop mods with SteamCMD, then exits. |
| `mschabhuettl/arma3-hc-docker-client` | Runs `arma3server -client` and restarts it whenever it stops or reports a connection problem. |

They are also pushed to GHCR as `ghcr.io/mschabhuettl/arma3-hc-docker-updater` and
`ghcr.io/mschabhuettl/arma3-hc-docker-client`. Docker Hub is the reference; if a tag from this page is missing or
older on GHCR, use Docker Hub.

Contents: [Quick start](#quick-start) | [Steam login and Steam Guard](#steam-login-and-steam-guard) |
[Configuration](#configuration) | [Versions and updates](#versions-and-updates) |
[More headless clients](#running-more-headless-clients) | [Troubleshooting](#troubleshooting) |
[Migrating from the 2024 images](#migrating-from-the-2024-images)

## How it works

- The updater downloads app 233780 (Arma 3 Dedicated Server) and every mod listed in `ARMA_MODS` into the
  `arma3_data` volume. The Linux server needs lowercase file names, so it then mirrors each mod as
  `/arma3/mods/@<id>` with lowercase paths, using symlinks to the downloaded files. Only missing or outdated links
  are changed on later runs.
- Each client container starts `/arma3/arma3server` as a headless client with a unique name
  (`HC_NAME_PREFIX` plus a random ID). The client is restarted after `HC_RESTART_DELAY` seconds when:
  - the process exits or crashes,
  - its output contains `kicked`, `authentication failed`, `Invalid ticket` or `not responding`,
  - it printed nothing for `HC_IDLE_TIMEOUT` seconds (off by default).
- `docker stop` stops the client cleanly: SIGTERM first, SIGKILL after 5 seconds. This fits into Docker's default
  stop timeout of 10 seconds.
- Both images run their processes as the unprivileged user `arma3` (uid 1000). The container starts as root only to
  fix the ownership of its volumes and then drops privileges.

## Quick start

Requirements: Docker with the Compose plugin, and a Steam account that owns Arma 3. Anonymous Steam login cannot
download the server files ("No subscription").

1. Get the compose file and the example configuration:

   ```bash
   git clone https://github.com/mschabhuettl/arma3-hc-docker.git
   cd arma3-hc-docker
   ```

2. Edit `arma3_hc_config.env`. Set at least `STEAM_USER`, `ARMA_HOST`, `ARMA_PORT`, `ARMA_PASS` and, if the
   server uses mods, `ARMA_MODS` (numeric workshop IDs separated by semicolons). Leave `STEAM_PASS` empty.

3. Log in to Steam once. SteamCMD asks for the password and, if the account uses it, for Steam Guard
   (see [Steam login and Steam Guard](#steam-login-and-steam-guard)):

   ```bash
   docker compose run --rm updater login
   ```

4. Download the server files and mods. The first run downloads several gigabytes and takes a while:

   ```bash
   docker compose up updater
   ```

   It ends with `Arma 3 Dedicated Server installation/update completed successfully.` and exit code 0.

5. Start the headless clients and watch one of them connect:

   ```bash
   docker compose up -d arma3-client-0 arma3-client-1
   docker compose logs -f arma3-client-0
   ```

The server has to accept the headless clients: list their address in `headlessClients[]` and `localClient[]` in
`server.cfg`, and place headless client slots in your missions.

## Steam login and Steam Guard

SteamCMD can keep a login session. That avoids a stored password and a Steam Guard question on every update.

1. Set `STEAM_USER` in `arma3_hc_config.env` and leave `STEAM_PASS` empty.
2. Run the login. It needs a terminal, so run it yourself and not from a script:

   ```bash
   docker compose run --rm updater login
   ```

3. Enter the password when SteamCMD asks for it. Nothing is shown while you type.
4. Answer Steam Guard. Depending on the account, SteamCMD asks for the code from the e-mail Steam sends you, for
   the code shown in the Steam mobile app, or it waits until you confirm the login in the mobile app.
5. The login is done when SteamCMD prints `Waiting for user info...OK` and the command returns.

The session is stored in the `arma3_steam` volume (the home directory of the `arma3` user), so
`docker compose up updater` works without password and code from now on. Steam can end such a session, for
example when the password changes. The updater then fails with `No cached credentials` and tells you to run the
login again.

Alternatively, set `STEAM_PASS`. The updater passes it to SteamCMD through a temporary file that only the
container user can read, never on a command line. This works only for accounts without Steam Guard, because nobody
can answer the question during an update: the updater does not wait for input and fails instead. The password
must not contain double quotes.

## Configuration

All settings are environment variables, read from `arma3_hc_config.env` through `env_file`.

| Variable | Used by | Description | Default |
|----------|---------|-------------|---------|
| `STEAM_USER` | updater | Steam user name. Required. | none |
| `STEAM_PASS` | updater | Steam password. Leave it empty when you use the cached login. | empty |
| `ARMA_HOST` | client | IP address or host name of the Arma 3 server. | `127.0.0.1` |
| `ARMA_PORT` | client | Port of the Arma 3 server. | `2302` |
| `ARMA_PASS` | client | Server password. | empty |
| `ARMA_MODS` | both | Workshop IDs separated by semicolons, e.g. `450814997;463939057`. The ID is the number at the end of the mod's workshop URL. Loaded as `-mod=mods/@<id>;...`. An entry that is not a number is not downloaded; the clients load it from `/arma3/mods/@<entry>`, where you can place your own mod. | none |
| `HC_NAME_PREFIX` | client | Prefix for the client name; a random 8 character ID is appended. | `arma3_hc_` |
| `HC_CPU_COUNT` | client | Passed as `-cpuCount`. | not set |
| `HC_EX_THREADS` | client | Passed as `-exThreads`. | not set |
| `HC_ADDITIONAL_PARAMS` | client | Extra `arma3server` parameters, separated by spaces. The example file sets `-nosplash -world=empty -nosound`. | empty |
| `HC_RESTART_DELAY` | client | Seconds to wait before restarting a stopped client. | `10` |
| `HC_IDLE_TIMEOUT` | client | Restart the client after this many seconds without any output. `0` disables it. Only enable it if your client logs regularly. | `0` |

One more variable is read by Docker Compose itself, not by the containers:

| Variable | Description | Default |
|----------|-------------|---------|
| `ARMA3_HC_TAG` | Image tag used by `docker-compose.yml`, see [Versions and updates](#versions-and-updates). | `latest` |

The inline comments in `arma3_hc_config.env` are understood by Docker Compose. `docker run --env-file` does not
remove them, so use a file without inline comments there.

## Volumes

| Volume | Mounted at | Content |
|--------|------------|---------|
| `arma3_data` | `/arma3` | Arma 3 Dedicated Server files |
| `arma3_mods` | `/arma3/steamapps/workshop/content/107410` | Downloaded workshop mods |
| `arma3_mods_dir` | `/arma3/mods` | Lowercase mod tree used by the clients |
| `arma3_logs` | `/logs` | Client logs (clients only) |
| `arma3_steam` | `/home/arma3` | SteamCMD and the cached Steam login (updater only) |

## Versions and updates

| Tag | Content | Changes over time |
|-----|---------|-------------------|
| `latest` | Latest commit on `main` | Yes: with every commit, and every Monday when it is rebuilt with the current Ubuntu packages |
| `2`, `2.0` | Newest release of that line | Yes, with each new release |
| `2.0.0` | One release | No |
| `<commit sha>` | One commit on `main` | No |

Releases are listed in [CHANGELOG.md](CHANGELOG.md). A change that needs action on your side gets a new first
number, so `2` is a good choice for most installations: it brings fixes, but no surprises. `latest` is the only tag
that receives Ubuntu security updates between releases.

To pin a version, set `ARMA3_HC_TAG` in a file named `.env` next to `docker-compose.yml`:

```bash
echo "ARMA3_HC_TAG=2" > .env
docker compose pull
```

To update the images, the game and the mods:

```bash
docker compose pull
docker compose up updater
docker compose up -d --force-recreate arma3-client-0 arma3-client-1
```

The last command starts the clients again with the new image and the new files. `docker compose restart` is enough
after an update that only changed game files or mods. To move to another version, change `ARMA3_HC_TAG` first.

## Running more headless clients

`docker-compose.yml` defines the shared client settings once (`x-client`) and two clients. To add a client on the
same host, add a service with a new number:

```yaml
  arma3-client-2:
    <<: *client
    container_name: arma3-client-2
```

Then start it with `docker compose up -d arma3-client-2`.

- All clients share the game files, the mods and the log volume. Each one gets its own random name, so nothing
  collides, and the server sees them as separate headless clients.
- A setting that should differ for one client goes into its service, for example
  `environment: { HC_NAME_PREFIX: "hc_east_" }`.
- Each client needs CPU and memory of its own. `HC_CPU_COUNT` limits the cores a client uses.
- The server must allow every client address in `headlessClients[]`, and the mission needs one headless client
  slot per client.
- Clients for a second server need their own environment file. Copy the repository directory under another name
  and change the `container_name` lines there. Compose then treats it as a separate project with its own volumes,
  so it downloads its own copy of the game files.

## Logs and health

The client output goes to `docker logs <container>` and to `/logs/<name>.log` in the `arma3_logs` volume. A log file
is rotated to `<name>.log.1` when it reaches 10 MiB, so each client keeps at most about 20 MiB. Every container
start uses a new name and therefore a new file; remove old files from the volume when you no longer need them.

Docker's own log storage is configured in the Docker daemon. Consider limiting it, for example with the
`max-size` and `max-file` options of the `json-file` or `local` logging driver.

The client image has a health check that reports whether `arma3server` is currently running
(`docker ps` shows `healthy` or `unhealthy`). It does not know whether the client is connected to the server.

## Troubleshooting

Start with the output: `docker compose logs updater` and `docker compose logs --tail 100 arma3-client-0`.

Updater:

| Message | Cause and fix |
|---------|---------------|
| `Error: STEAM_USER is not set.` | Set `STEAM_USER` in `arma3_hc_config.env`. |
| `No cached credentials` / `a cached login is required` | `STEAM_PASS` is empty and there is no saved login, or Steam ended the session. Run `docker compose run --rm updater login`. |
| `Steam rejected the password.` | Wrong `STEAM_USER` or `STEAM_PASS`. Several wrong attempts lock the login for a while. |
| `The account is protected by Steam Guard` | A password alone is not enough. Leave `STEAM_PASS` empty and run the login command once. |
| `does not own Arma 3` (`No subscription`) | The account, or an anonymous login, may not download the server. Use an account that owns Arma 3. |
| `Steam blocks logins for a while` (`Rate Limit Exceeded`) | Too many login attempts. Wait before you try again. |
| `could not download N mod(s): ...` | SteamCMD reported an error for these workshop IDs or left their directory empty. Check the IDs and run the updater again; large mods sometimes need more than one run. The other mods are ready to use. |
| `is not a numeric workshop ID and is not downloaded` | `ARMA_MODS` contains a name. Use the number from the workshop URL, or place your own mod in `/arma3/mods/@<name>`. |
| `must not contain double quotes` | Change the Steam password or use the cached login. |
| `Changing ownership of /arma3 ... this may take a while` | One-time step after moving from the 2024 images. Let it finish. |

Client:

| Symptom | Cause and fix |
|---------|---------------|
| `Error: /arma3/arma3server not found or not executable.` | The updater has not finished successfully yet. Run `docker compose up updater`. |
| `Warning: mod directory /arma3/mods/@... not found.` | The mod is in `ARMA_MODS` but was not downloaded. Run the updater and check its output. |
| `detected issue: ... kicked`, restarting again and again | The server refuses the client. Check `headlessClients[]` in `server.cfg`, the server password, and that server and clients load the same mods in the same versions. |
| `detected issue: ... authentication failed` or `Invalid ticket` | The server or Steam rejected the session. The client restarts by itself; if it keeps happening, update the game and the mods on both sides. |
| `exited with code 139` (or another code) and a restart | `arma3server` crashed or stopped. Look at the lines before it; a missing or broken mod is the usual reason. |
| `no output for N seconds` and a restart | `HC_IDLE_TIMEOUT` is set and the client was quiet for that long. Raise it or set it to `0`. |
| `Warning: HC_RESTART_DELAY=... is not a number of seconds` | The value is invalid and the default is used. Write a plain number. |
| The client runs but does not appear on the server | Check `ARMA_HOST` and `ARMA_PORT`, that the server is reachable from the container, and the headless client slots of the mission. |
| `Permission denied` on a bind-mounted directory | The processes run as uid 1000. Give that user write access to the host directory. |
| Container is `unhealthy` | `arma3server` is not running, for example during the restart delay or a restart loop. See the log. |

If this does not help, open an issue with the bug report form. It asks for the versions and logs that are needed.

## Building the images yourself

`docker-compose.custom-build.yml` defines the same services and volumes, but builds the images from this checkout
instead of pulling them:

```bash
docker compose -f docker-compose.custom-build.yml build
docker compose -f docker-compose.custom-build.yml run --rm updater login
docker compose -f docker-compose.custom-build.yml up updater
docker compose -f docker-compose.custom-build.yml up -d arma3-client-0 arma3-client-1
```

## Migrating from the 2024 images

The images published until November 2024 had no version numbers. Compose files, environment files, volume names and
image names from that time keep working with version 2. What changes:

- The processes run as user `arma3` (uid 1000) instead of root. The first start changes the ownership of the
  existing volumes once; with a large installation this takes a few minutes. Bind-mounted host directories are
  changed to uid 1000 as well.
- The updater exits with an error when a mod could not be downloaded. Before, it reported success.
- Steam login: add the `arma3_steam` volume to keep the login between runs, see below.

Steps:

1. Update your compose file from `docker-compose.yml` in this repository, or at least add the `arma3_steam` volume
   to the updater service and to the `volumes:` list:

   ```yaml
   services:
     updater:
       volumes:
         - arma3_steam:/home/arma3
   volumes:
     arma3_steam:
   ```

   The `command:` lines and the bind mount of `arma3_hc_config.env` are no longer needed. If they stay, they are
   ignored.

2. `docker compose pull`, then `docker compose run --rm updater login` once, and empty `STEAM_PASS`.
3. `docker compose up updater`, then `docker compose up -d --force-recreate arma3-client-0 arma3-client-1`.

To stay on the old images, or to go back, use the last build from 2024 in your compose file:
`mschabhuettl/arma3-hc-docker-updater:f328fe2755b8fdff6c0a628f1093e47925c9dcb9` and
`mschabhuettl/arma3-hc-docker-client:f328fe2755b8fdff6c0a628f1093e47925c9dcb9`. Going back after the ownership
change works, because the old images run as root.

## Development

```bash
shellcheck ./*.sh .github/*.sh tests/*.sh tests/stubs/*
hadolint Dockerfile.client Dockerfile.updater
actionlint
docker compose -f docker-compose.yml config -q
docker compose -f docker-compose.custom-build.yml config -q
tests/run.sh
```

`tests/run.sh` builds both images and runs them with stand-ins for `arma3server` and `steamcmd` (`tests/stubs`),
so no Steam account or game files are needed. It covers install and update, the Steam login cases, restarts, clean
stops, log rotation, every variable from the table above and a full `docker compose` run with the example
environment file. To test existing images, set `CLIENT_IMAGE` and `UPDATER_IMAGE`.

CI runs the same checks on every push and pull request, scans the images for known vulnerabilities and publishes
them only from `main` and from release tags (`vX.Y.Z`).

## License

MIT, see [LICENSE](LICENSE).

## Acknowledgments

Thanks to [Dan Albert](https://github.com/DanAlbert) for the original Arma 3 headless client Docker image this
project builds on.
