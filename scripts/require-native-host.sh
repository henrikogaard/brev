# Source before touching a running app, native toolchain, UI or Keychain.
# local-job is the personal Mac launcher. A direct script can run outside
# that queue, so check its installation as well as the inherited marker.
if [[ -n "${LOCAL_JOB_ACTIVE:-}" || -e "$HOME/.local/bin/local-job" ]]; then
  echo "Brev: native verification is disabled on this personal Mac. Use the designated development Mac." >&2
  exit 77
fi
