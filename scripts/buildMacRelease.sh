#!/bin/bash
# Older installations of the SSH signing agent invoke this checkout-relative path.
exec /bin/bash "$(dirname "$0")/release/buildMacRelease.sh" "$@"
