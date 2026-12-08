#!/usr/bin/env bash
# Delete the local kind cluster and everything in it, including database data.
set -euo pipefail
kind delete cluster --name atlas
