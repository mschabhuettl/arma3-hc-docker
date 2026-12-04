#!/bin/bash
# Run the given command as the unprivileged user arma3. Volumes created by
# older, root-based versions of these images are handed over to arma3 once.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  exec "$@"
fi

for dir in /arma3 /logs /home/arma3; do
  if [ -d "$dir" ] && [ -n "$(find "$dir" \( ! -user arma3 -o ! -group arma3 \) -print -quit)" ]; then
    echo "Changing ownership of $dir to arma3 (one-time migration, this may take a while)..."
    chown -R -h arma3:arma3 "$dir" || echo "Warning: could not change ownership of $dir (read-only mount?)"
  fi
done

export HOME=/home/arma3 USER=arma3 LOGNAME=arma3
exec setpriv --reuid=arma3 --regid=arma3 --init-groups -- "$@"
