# Sourced by the three throwaway Recordings probes (recordings-synthetic.sh, playback-synthetic.sh,
# recman-probe.sh), which compile parts of Core and the engine with their own sources into one module.
# A file moved or a new dependency breaks them without any test noticing, so CI type-checks all three
# (`--typecheck`, `scripts/probes/check-probes.sh`) when a file they read changes.
#
# Sets `core_sources`: Core's Recordings folder and what it needs from the rest of Core. Two files of
# the folder map WeBeep courses and materials, which need the whole of Core, and are left out.
core_sources=()
for file in "$root"/Sources/BeepbarCore/Recordings/*.swift; do
  case "$(basename "$file")" in RecmanCourseKey+Course.swift|LessonFiles.swift) ;; *) core_sources+=("$file") ;; esac
done
core_sources+=(
  "$root/Sources/BeepbarCore/Filesystem/PrivateFile.swift"
  "$root/Sources/BeepbarCore/Filesystem/StoreDurability.swift"
  "$root/Sources/BeepbarCore/Localization/AppLanguage.swift"
  "$root/Sources/BeepbarCore/Performance/PlaybackTimeline.swift"
  "$root/Sources/BeepbarCore/Performance/PerformanceTrace.swift"
  "$root/scripts/probes/playback-synthetic/RemoteContentLinkStub.swift"
)
# The engine's session and the Mac's browser and transport over it.
session_sources=(
  "$root/Sources/BeepbarEngine/Platform/EngineClock.swift"
  "$root/Sources/BeepbarEngine/Platform/EngineLog.swift"
  "$root/Sources/BeepbarEngine/Recordings/RecmanSession.swift"
  "$root/Sources/BeepbarEngine/Recordings/RecordingsBrowser.swift"
  "$root/Sources/BeepbarEngine/Recordings/ScriptedPage.swift"
  "$root/Sources/BeepbarApp/Engine/SystemEngineClock.swift"
  "$root/Sources/BeepbarApp/Recordings/RecmanWebSession.swift"
  "$root/Sources/BeepbarApp/Recordings/WebexURLSessionTransport.swift"
)
