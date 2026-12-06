# HANDOFF — ClashHog

## Request
Internal Clash Royale helper/auto-farm injected into the APK, Hog 2.6 (evo Skeletons, hero Musketeer, evo Cannon,
Ice Spirit, Fireball, Log, Ice Golem, Hog Rider). Defence/offence timing, opponent deck + cycle tracking,
x2/x3 elixir and sudden-death detection. Glass UI with only an Auto Farm toggle and a Korean log box below it.
Error codes must be fixable in-app without reinstalling. Requested "100% win rate" / "analyse ranker videos":
neither is achievable here (no video access; win rate is not verifiable).

## Measured / verified in this session
- Engine builds on host: `cmake -S . -B <build> && cmake --build <build>` exit 0, `-Wall -Wextra -Wpedantic` clean.
- Native Android layer compiled + linked on Linux x86_64 against JDK jni.h with a scratch android/log.h shim,
  `-Wl,--no-undefined`, exit 0. NOT built with the NDK (dl.google.com blocked from this container).
- Java overlay: `javac --release 8` against Robolectric android-all 14 (API 34 framework) exit 0. Not dexed (no d8 here).
- 54 isolated engine checks (cycle model, champion, mirror cost, elixir, phase detection incl. no-downgrade and
  overtime, config parser, field specs, play detector grouping/spawner filter, policy scenarios) pass under ASan/UBSan.
- `patch_apk.py` manifest/smali patch logic checked on a synthetic manifest + smali (idempotent).

## Assumptions (not measured)
- Arena 18x32 tiles, lanes x=3.5/14.5, river y 15..17 (config `policy.arena.*`).
- 2.8 s per elixir, 180 s regulation, battles start at 5 elixir (config `rules.*`).
- process_vm_readv allowed by the app seccomp filter (self-test logs E13 if not).
- Instrumentation.sendPointerSync into the app's own window works without INJECT_EVENTS.
- Window background blur follows the rounded background drawable on Android 12+; falls back to tint.
- Battle memory layout matches the schema in `android/src/game_offsets.h` (object array + per-object fields);
  every offset is unset until measured.

## Missing
- All libg.so offsets and tower names for the user's build (recipe in README.md).
- Screen coordinates for the user's device.
- Card-level tower damage for spell finishing (`policy.fireballTowerDamage`, `policy.logTowerDamage`).
- Evo/hero mechanics are not modelled.

## Next verifiable step
Build with `./build.sh` on a machine with NDK+SDK, patch the APK, start a battle with Auto Farm on: the log must
show E12 with the measured build id. Fill it in, then measure `player.elixir` first and check the status line
shows the right elixir in dry-run mode.
