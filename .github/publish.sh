#!/bin/bash
# Push the images that CI built and tested to one registry.
#
# Usage: publish.sh REPOSITORY   (mschabhuettl or ghcr.io/mschabhuettl)
#
# Expects the images as arma3-hc-docker-{updater,client}:test in the local
# Docker daemon and a finished `docker login`. The tags follow from the event:
#   v1.2.3 tag             1.2.3, 1.2 and 1 (only 1.2.3-rc.1 for a pre-release)
#   push to main           latest and the commit SHA
#   scheduled rebuild      latest
# Writes a result per tag to the job summary and fails if any push failed.
set -uo pipefail

repository=$1
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}

if [ "$GITHUB_REF_TYPE" = tag ]; then
  version=${GITHUB_REF_NAME#v}
  tags=("$version")
  if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    tags+=("${version%.*}" "${version%%.*}")
  fi
elif [ "$GITHUB_EVENT_NAME" = schedule ]; then
  tags=(latest)
else
  tags=(latest "$GITHUB_SHA")
fi

failed=0
denied=0
echo "### Publishing to $repository" >> "$summary"
echo >> "$summary"
for image in updater client; do
  for tag in "${tags[@]}"; do
    target="$repository/arma3-hc-docker-$image:$tag"
    docker tag "arma3-hc-docker-$image:test" "$target"
    if output=$(docker push "$target" 2>&1); then
      echo "$output"
      echo "- \`$target\` published, $(grep -o 'sha256:[0-9a-f]*' <<< "$output" | tail -n 1)" >> "$summary"
    else
      echo "$output"
      failed=1
      echo "- \`$target\` **not published**: $(tail -n 1 <<< "$output")" >> "$summary"
      if grep -q "denied" <<< "$output"; then
        denied=1
      fi
    fi
  done
done

if [ "$denied" -eq 1 ] && [[ "$repository" == ghcr.io/* ]]; then
  {
    echo
    echo "**GHCR refused the push.** The packages \`arma3-hc-docker-updater\` and \`arma3-hc-docker-client\`"
    echo "exist already and do not give the Actions of this repository write access. Only the owner of the"
    echo "packages can grant it, in the settings of each package. Nothing in this repository can fix it."
    echo "Docker Hub is published by a separate job; this failure does not affect it."
  } >> "$summary"
fi
exit "$failed"
