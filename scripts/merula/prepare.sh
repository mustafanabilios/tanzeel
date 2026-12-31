# Sourced before every xcodebuild of Tanzeel:  source scripts/merula/prepare.sh
# Gets Merula's playback engine and makes it build on Xcode 26 (it is written for Xcode 27).
# Use the packages it fetched with:  -clonedSourcePackagesDirPath "$HOME/spm"
{
  CONFIG="${RUNNER_TEMP:-/tmp}/merula.xcconfig"
  : > "$CONFIG"
  if [[ "$(xcodebuild -version)" == *"Xcode 26"* ]]; then
    # The engine has expressions the older compiler gives up on too early.
    echo 'OTHER_SWIFT_FLAGS = $(inherited) -Xfrontend -solver-scope-threshold=100000000 -Xfrontend -solver-memory-threshold=4000000000 -Xfrontend -solver-expression-time-threshold=900' >> "$CONFIG"
  fi
  # Keys for the subtitle services. Without them people can still enter their own.
  [ -n "${OPENSUBTITLES_API_KEY:-}" ] && echo "OPENSUBTITLES_API_KEY = $OPENSUBTITLES_API_KEY" >> "$CONFIG"
  [ -n "${SUBDL_API_KEY:-}" ] && echo "SUBDL_API_KEY = $SUBDL_API_KEY" >> "$CONFIG"
  export XCODE_XCCONFIG_FILE="$CONFIG"
  for TRY in 1 2 3; do
    xcodebuild -resolvePackageDependencies -project Tanzeel.xcodeproj -scheme Tanzeel -clonedSourcePackagesDirPath "$HOME/spm" > "${RUNNER_TEMP:-/tmp}/resolve.log" 2>&1 && break
    tail -5 "${RUNNER_TEMP:-/tmp}/resolve.log"; sleep 10
  done
  grep -E "^  [A-Za-z]+: " "${RUNNER_TEMP:-/tmp}/resolve.log" || true
  # One line of the engine's benchmark, which nothing here runs, does not compile for devices on Xcode 26.
  BENCH="$HOME/spm/checkouts/AetherEngine/Sources/AetherEngine/Diagnostics/PerFrameBenchmark.swift"
  if [ -f "$BENCH" ] && [[ "$(xcodebuild -version)" == *"Xcode 26"* ]]; then
    chmod u+w "$BENCH"
    sed -i '' 's/func median(_ key: KeyPath<FrameUpscaler.StageTimes, Double>)/func median(_ key: KeyPath<FrameUpscaler.StageTimes, Double> \& Sendable)/' "$BENCH"
  fi
}
