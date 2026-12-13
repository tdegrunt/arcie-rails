#!/bin/sh
# (Re)starts the arcie-rails demo app in this checkout's devcontainer, in the
# background, on http://app.<environment>.orb.local:4000/arcie. Output goes to
# test/dummy/log/server.log.
cd "$(dirname "$0")/.." || exit 1
env_name="$(sed -n 's/^ENV_NAME=//p' .devcontainer/.env 2>/dev/null)"
[ -n "$env_name" ] || { echo "No environment for this checkout, start it with bin/de up" >&2; exit 1; }
url="http://app.$env_name.orb.local:4000/arcie"

# Puma names its process after what it listens on: "puma 8.0.2 (tcp://0.0.0.0:4000) [arcie-rails]"
bin/de exec sh -c 'pkill -f "^puma .*:4000\)" && while pgrep -f "^puma .*:4000\)" >/dev/null; do sleep 0.5; done; true'
# Detached from the exec session, which ends right away
bin/de exec sh -c 'mkdir -p test/dummy/log && setsid nohup bundle exec rake dummy > test/dummy/log/server.log 2>&1 < /dev/null &'

for _ in $(seq 1 30); do
  curl -s -o /dev/null "$url" && echo "Demo app running on $url" && exit 0
  sleep 2
done
echo "Demo app did not start, see test/dummy/log/server.log" >&2
exit 1
