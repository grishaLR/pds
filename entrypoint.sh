#!/bin/bash
# entrypoint.sh — Starts the PDS.
#
# This PDS is private (single user + close friends). SQLite backup via
# Litestream and the periodic actor snapshot/key backup have been removed;
# SQLite uses its normal built-in WAL autocheckpointing.

set -euo pipefail

exec node --enable-source-maps index.js
