#!/bin/sh
set -eu
exec node --experimental-strip-types "$(dirname "$0")/deploy.mjs" "$@"
