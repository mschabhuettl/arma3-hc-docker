#!/bin/bash
# Install or update the Arma 3 server files and workshop mods with SteamCMD,
# then mirror the mods into a lowercase tree of symlinks in /arma3/mods.
#
# Usage: start_updater.sh          run the update
#        start_updater.sh login    log in interactively once (password and
#                                  Steam Guard prompt); the session is cached
#                                  in the home directory volume
set -euo pipefail

export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

STEAMCMD=/usr/games/steamcmd
INSTALL_DIR=/arma3
MODS_DIR="$INSTALL_DIR/steamapps/workshop/content/107410"
LOWERCASE_MODS_DIR="$INSTALL_DIR/mods"

if [ -z "${STEAM_USER:-}" ]; then
  >&2 echo "Error: STEAM_USER is not set."
  exit 1
fi

if [ ! -x "$STEAMCMD" ]; then
  >&2 echo "Error: steamcmd not found at $STEAMCMD. Verify installation."
  exit 1
fi

if [ "${1:-}" = "login" ]; then
  echo "Logging in to Steam as $STEAM_USER. Enter the password and Steam Guard code when asked."
  exec "$STEAMCMD" +login "$STEAM_USER" +quit
fi
if [ $# -gt 0 ]; then
  echo "Note: ignoring command arguments; configuration is read from environment variables only."
fi

if [[ "$STEAM_USER" == *'"'* || "${STEAM_PASS:-}" == *'"'* ]]; then
  >&2 echo "Error: STEAM_USER and STEAM_PASS must not contain double quotes."
  exit 1
fi

mods=()
IFS=';' read -ra mod_entries <<< "${ARMA_MODS:-}"
for mod in "${mod_entries[@]}"; do
  mod="${mod//[[:space:]]/}"
  if [[ "$mod" =~ ^[0-9]+$ ]]; then
    mods+=("$mod")
  elif [ -n "$mod" ]; then
    echo "Warning: ARMA_MODS entry '$mod' is not a numeric workshop ID and is not downloaded." \
      "The clients will look for it in $LOWERCASE_MODS_DIR/@$mod."
  fi
done

# The login line lives in a private temporary file, so the password never
# appears on a command line. SteamCMD does not echo login commands.
runscript=$(mktemp)
steam_log=$(mktemp)
trap 'rm -f "$runscript" "$steam_log"' EXIT
{
  echo "@ShutdownOnFailedCommand 1"
  echo "@NoPromptForPassword 1"
  echo "force_install_dir $INSTALL_DIR"
  if [ -n "${STEAM_PASS:-}" ]; then
    echo "login \"$STEAM_USER\" \"$STEAM_PASS\""
  else
    echo "login \"$STEAM_USER\""
  fi
  echo "app_update 233780 validate"
  for mod in "${mods[@]}"; do
    echo "workshop_download_item 107410 $mod validate"
  done
  echo "quit"
} > "$runscript"

echo "Running SteamCMD to update Arma 3 server files and ${#mods[@]} mod(s)..."
status=0
# Standard input is closed, so a password or Steam Guard prompt fails at once
# instead of waiting for an answer nobody can give.
"$STEAMCMD" +runscript "$runscript" < /dev/null 2>&1 | tee "$steam_log" || status=$?
if [ "$status" -ne 0 ]; then
  >&2 echo "Error: Arma 3 Dedicated Server installation/update failed (SteamCMD exit code $status)."
  if grep -q "No subscription" "$steam_log"; then
    >&2 echo "The Steam account $STEAM_USER does not own Arma 3, which is required to download the server files."
  elif grep -q "Invalid Password" "$steam_log"; then
    >&2 echo "Steam rejected the password. Check STEAM_USER and STEAM_PASS," \
      "or leave STEAM_PASS empty and run: docker compose run --rm updater login"
  elif grep -q -i -E "Steam Guard|Two-factor|Auth Code" "$steam_log"; then
    >&2 echo "The account is protected by Steam Guard, so a password alone is not enough." \
      "Log in once with: docker compose run --rm updater login"
  elif grep -q "Rate Limit" "$steam_log"; then
    >&2 echo "Steam blocks logins for a while after too many attempts. Wait before you try again."
  elif [ -z "${STEAM_PASS:-}" ]; then
    >&2 echo "STEAM_PASS is empty, so a cached login is required. Run: docker compose run --rm updater login"
  fi
  exit 1
fi
echo "Arma 3 Dedicated Server installation/update completed successfully."

# SteamCMD exits with code 0 even when a workshop download failed
failed_mods=()
for mod in "${mods[@]}"; do
  if grep -q -E "ERROR!.*item ${mod}([^0-9]|\$)" "$steam_log" || [ -z "$(ls -A "$MODS_DIR/$mod" 2>/dev/null)" ]; then
    failed_mods+=("$mod")
  fi
done
finish() {
  if [ "${#failed_mods[@]}" -gt 0 ]; then
    >&2 echo "Error: SteamCMD could not download ${#failed_mods[@]} mod(s): ${failed_mods[*]}." \
      "Check the workshop IDs and run the updater again."
    exit 1
  fi
  exit 0
}

if [ ! -d "$MODS_DIR" ]; then
  echo "No mods found in $MODS_DIR."
  finish
fi

# Mirror every mod as @<id> with lowercase paths. Only links that are missing
# or wrong are touched, so a rerun is cheap and running clients keep working.
echo "Updating lowercase mods in $LOWERCASE_MODS_DIR..."
mkdir -p "$LOWERCASE_MODS_DIR"
declare -A existing=() wanted=()
while IFS= read -r -d '' path && IFS= read -r -d '' target; do
  existing["$path"]=$target
done < <(find "$LOWERCASE_MODS_DIR" -type l -printf '%p\0%l\0')

shopt -s nullglob
for mod_path in "$MODS_DIR"/*; do
  if [ ! -d "$mod_path" ]; then
    echo "Warning: $mod_path is not a directory"
    continue
  fi
  mod_dir="$LOWERCASE_MODS_DIR/@$(basename "$mod_path")"
  mkdir -p "$mod_dir"
  while IFS= read -r -d '' type && IFS= read -r -d '' rel; do
    link="$mod_dir/${rel,,}"
    if [ "$type" = "d" ]; then
      # A file in the workshop tree became a directory: replace its link
      if [ -L "$link" ]; then
        rm -f "$link"
      fi
      [ -d "$link" ] || mkdir -p "$link"
    else
      # A directory in the workshop tree became a file: replace the directory
      if [ -d "$link" ] && [ ! -L "$link" ]; then
        rm -rf "$link"
      fi
      wanted["$link"]=1
      if [ "${existing["$link"]:-}" != "$mod_path/$rel" ] || [ ! -L "$link" ]; then
        ln -sfn "$mod_path/$rel" "$link"
      fi
    fi
  done < <(find "$mod_path" -mindepth 1 -printf '%y\0%P\0')
  echo "Lowercase mod ready: $mod_dir"
done

# Drop links into the workshop tree that no longer have a source file, and the
# directories left empty. Anything else in the mods directory is left alone.
for link in "${!existing[@]}"; do
  if [ -L "$link" ] && [ -z "${wanted["$link"]:-}" ] && [[ "${existing["$link"]}" == "$MODS_DIR"/* ]]; then
    rm -f "$link"
  fi
done
find "$LOWERCASE_MODS_DIR" -mindepth 1 -depth -type d -empty -delete
echo "Lowercase mods updated successfully."
finish
