#!/usr/bin/env bash
# Build the ytdl-sub VA-API image, push it to ghcr.io and point values.yaml at it.
# The tag is the base image version in the Dockerfile's FROM line.
# Logs in to ghcr.io with the gh CLI's token, which needs the write:packages scope:
#   gh auth refresh -h github.com -s write:packages
#
# Usage: scripts/ytdl-sub-image.sh

set -euo pipefail

cd "$(dirname "$0")/../k3s/apps/media/ytdl-sub"

TAG="$(sed -n 's/^FROM .*ytdl-sub://p' Dockerfile)"
IMAGE="ghcr.io/mathielo/ytdl-sub-vaapi:$TAG"

# Docker keeps the token unencrypted in ~/.docker/config.json until logout.
trap 'docker logout ghcr.io' EXIT
gh auth token | docker login ghcr.io -u mathielo --password-stdin

docker build -t "$IMAGE" .
docker push "$IMAGE"

sed -i "/ytdl-sub-vaapi\$/{n;s/tag: .*/tag: \"$TAG\"/}" values.yaml
echo "Pushed $IMAGE and set its tag in values.yaml"
