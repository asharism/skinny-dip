#!/bin/bash
# Run a drive script (SKINNYDIP_DRIVE) in the agent build of Skinny and print the result.
#
#   scripts/drive.sh <steps.json> [--no-build] [--keep-open] [--keep-scratch] [--open file.md]
#
# Builds Debug into .build/agent under bundle ID com.hitesh.SkinnyDipAgent (never the real
# one: it shares the user's Scratch Documents), copies the steps into that container's tmp,
# launches the app, waits for <steps>.result.json, prints it, quits the app, and exits
# non-zero if any step failed. Step format: .claude/skills/drive-app/SKILL.md
set -euo pipefail

[[ $# -ge 1 && -f $1 ]] || { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
steps=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); shift
build=1; keep=0; keep_scratch=0; open_path=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --no-build) build=0 ;;
    --keep-open) keep=1 ;;
    --keep-scratch) keep_scratch=1 ;;
    --open)
      shift
      [[ $# -ge 1 && -f $1 ]] || { echo "--open needs a file" >&2; exit 2; }
      # Resolve here, while the caller's working directory is unchanged. A relative
      # path has to already be absolute before anything else cds.
      open_path=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
      ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

bundle_id=${SKINNY_AGENT_BUNDLE_ID:-com.hitesh.SkinnyDipAgent}  # override to run beside another agent build
derived=.build/agent
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
app="$root/$derived/Build/Products/Debug/Skinny.app"
binary="$app/Contents/MacOS/Skinny"
container="$HOME/Library/Containers/$bundle_id/Data"
tmp="$container/tmp"

if [[ $build == 1 || ! -d $app ]]; then
  command -v xcodegen >/dev/null && xcodegen generate >/dev/null
  xcodebuild build -scheme SkinnyDip -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" SKINNY_BUNDLE_ID="$bundle_id" -quiet
fi

if pgrep -f "$binary" >/dev/null; then
  echo "The agent build is already running; quit it first." >&2
  exit 1
fi

mkdir -p "$tmp"
name=drive-$(date +%Y%m%d-%H%M%S)-$$.json
cp "$steps" "$tmp/$name"
result="$tmp/$name.result.json"
rm -f "$result"

# Start from no Scratch Documents and no saved windows, in this bundle's container only.
# --keep-scratch leaves them: another agent build shares this container.
if [[ $keep_scratch == 0 ]]; then
  rm -rf "$container/Library/Application Support/Skinny Dip/Scratch" \
         "$container/Library/Saved Application State/$bundle_id.savedState"
fi

if [[ -n $open_path ]]; then
  # A document operand, not `--args`. `--args` lands in argv, which DocumentGroup
  # never opens. The sidecar tells the drive which window is that document when
  # other Tabs restored too. The path was made absolute while parsing arguments.
  printf '%s' "$open_path" > "$tmp/$name.open"
  open -n -F -a "$app" --env "SKINNYDIP_DRIVE=$tmp/$name" "$open_path"
else
  open -n -F -a "$app" --env "SKINNYDIP_DRIVE=$tmp/$name"
fi
pid=""
for _ in $(seq 60); do
  pid=$(pgrep -f "$binary" | head -1 || true)
  [[ -n $pid ]] && break
  sleep 0.5
done
[[ -n $pid ]] || { echo "App did not start" >&2; exit 1; }
[[ $keep == 1 ]] || trap 'kill "$pid" 2>/dev/null || true' EXIT

state() { python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get("state",""))
except Exception: print("")' "$result"; }

for _ in $(seq 600); do
  [[ $(state) == done ]] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.5
done
[[ -f $result ]] || { echo "No result written" >&2; exit 1; }
cp "$result" "${steps%.json}.result.json"
cat "$result"
python3 -c 'import json,sys
r = json.load(open(sys.argv[1]))
sys.exit(0 if r.get("state") == "done" and r.get("ok") else 1)' "$result"
