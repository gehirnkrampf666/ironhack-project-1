#!/bin/bash
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y redis-server postgresql

systemctl enable --now redis-server
systemctl enable --now postgresql