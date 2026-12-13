#!/bin/sh
# The container is restarted by Docker's restart policy, not OpenRC.
# update.sh only needs add/del to succeed while replacing the x-ui.rc file.
set -eu
[ "${1:-}" = "x-ui" ] || exit 1
case "${2:-}" in
  add|del) exit 0 ;;
  *) exit 2 ;;
esac
