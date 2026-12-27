#!/usr/bin/env bash
# Install the docker module: container runtime for running extra workloads.
# Idempotent; apt-based systems install docker.io.
set -eu
if command -v docker >/dev/null 2>&1; then
  echo "docker already installed"
else
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q docker || dnf install -y -q moby-engine
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm docker
  else
    echo "no supported package manager found" >&2; exit 1
  fi
fi
systemctl enable --now docker 2>/dev/null || service docker start 2>/dev/null || true
echo "docker installed (manage with: docker run ...)"
