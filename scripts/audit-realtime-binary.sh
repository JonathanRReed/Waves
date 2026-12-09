#!/bin/sh
# Checks the realtime render path in a built Waves binary for calls the source
# audit (audit-realtime-callback.sh) cannot see: calls into other files and
# modules, and calls the compiler inserts, such as swift_beginAccess for a class
# property or the uniqueness check and copy behind writing an array element.
#
# Usage: scripts/audit-realtime-binary.sh [path/to/Waves]
# Build first: swift build -c release --product Waves
# Add a function here whenever the render path starts calling it.
set -eu
binary="${1:-.build/release/Waves}"
[ -f "$binary" ] || { echo "missing binary: $binary (build with -c release first)" >&2; exit 2; }
work=$(mktemp -d)
pattern='PerAppTapController\.(render|renderTappedAudio|validatesCallbackGeometry|zeroOutput)\(|closure #1 in PerAppTapController\.start\(\)|VoiceBandEnergyAnalyzer\.(analyze|analyzeSamples)|TapDSP\.|EqualizerDSP\.process|TapRenderStateBox\.(read|markRenderTick|holdLevels|flagGeometryMismatch|clearLevels)|WavesOutputChannelMap(Prepare|Write)|WavesAtomicTapRenderState(LoadControls|MarkRenderTick|HoldLevels|FlagGeometryMismatch|ClearLevels)'
forbidden='swift_(beginAccess|endAccess|retain|release|bridgeObject|allocObject|isUniquelyReferenced|once|task|unknownObject|dynamicCast|getGenericMetadata|getWitnessTable|deallocObject)|_consumeAndCreateNew|^_?(malloc|calloc|realloc|free)$|objc_|os_unfair_lock|pthread_mutex|dispatch_'
otool -Iv "$binary" | awk '/__stubs/ {s=1; next} /^Indirect symbols/ {s=0} s && $1 ~ /^0x/ {sub(/^0x0*/, "", $1); print $1, $3}' > "$work/stubs"
nm -U "$binary" | awk '$2 ~ /^[tT]$/ {print $3}' > "$work/mangled"
swift demangle --simplified < "$work/mangled" > "$work/demangled"
paste -d '\t' "$work/mangled" "$work/demangled" | grep -E "	.*($pattern)" | grep -v "	merged " > "$work/targets"
status=0
[ -s "$work/targets" ] || { rm -rf "$work"; echo "no realtime functions found in $binary" >&2; exit 2; }
# Prints what a function calls: stub names, or the local symbol it branches to.
calls_of() {
  objdump -d --no-show-raw-insn --disassemble-symbols="$1" "$binary" 2>/dev/null \
    | awk '$2 == "bl" || $2 == "b" {print $3, $4}' > "$work/branches" || true
  while read -r address label; do
    hex=$(printf '%s' "$address" | sed 's/^0x0*//')
    stub=$(awk -v a="$hex" '$1 == a {print $2}' "$work/stubs")
    if [ -n "$stub" ]; then
      echo "$stub"
    else
      printf '%s\n' "$label" | tr -d '<>' | sed 's/+0x[0-9a-f]*$//' | grep -vx "$1" || true
    fi
  done < "$work/branches"
}
while IFS='	' read -r sym name; do
  calls_of "$sym" > "$work/calls"
  # The linker folds identical helpers into one "merged" symbol, which the
  # target list skips, so look one level into the ones called from here.
  for merged in $(sort -u "$work/calls" | grep 'Tm$' || true); do
    calls_of "$merged" >> "$work/calls"
  done
  bad=$(sort -u "$work/calls" | swift demangle --simplified | grep -E "$forbidden" || true)
  if [ -n "$bad" ]; then
    status=1
    echo "FORBIDDEN in $name"
    printf '%s\n' "$bad" | sed 's/^/    /'
  else
    echo "clean: $name"
  fi
done < "$work/targets"
rm -rf "$work"
[ "$status" -eq 0 ] && echo "realtime binary audit passed: $binary"
exit $status
