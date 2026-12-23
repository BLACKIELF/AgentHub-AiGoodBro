# AiGoodBro 4.1.0 (181) optimization report

## Baseline and signed results

The baseline was recorded before source edits at `a1fd142` using the archived 4.0.0 (180) arm64 app and DMG. The new measurements use the signed arm64 release build and its verified UDZO disk image. Sizes are bytes of regular files, excluding symlinks inside the app. The entire app also includes its top-level Info.plist and signature. Negative changes indicate savings.

| Component | 4.0.0 bytes | 4.1.0 bytes | Change |
| --- | ---: | ---: | ---: |
| MacOS/AiGoodBro | 51,328,176 | 21,269,568 | -30,058,608 |
| Resources/AiGoodBro-icon.png | 954,201 | 954,201 | 0 |
| Resources/AiGoodBro-wechat.jpg | 165,176 | 165,176 | 0 |
| Resources/AiGoodBro.icns | 1,718,715 | 1,718,715 | 0 |
| Resources/AntigravityProxy | 33,789,431 | 33,789,431 | 0 |
| Resources/CLI_PROVIDER_NOTICES.md | 6,491 | 6,491 | 0 |
| Resources/CompanionHub | 7,394,959 | 7,395,090 | +131 |
| Resources/CompanionSkill | 228,925 | 228,925 | 0 |
| Resources/LocalProxy | 36,395,393 | 36,395,393 | 0 |
| Resources/Palettes | 91,909 | 91,909 | 0 |
| Resources/SkillLibrary | 129,420 | 129,420 | 0 |
| Resources/SupportTools | 27,513 | 27,513 | 0 |
| Resources/THIRD_PARTY_NOTICES.txt | 7,595 | 7,595 | 0 |
| Resources/TokenMonitorEngine | 35,635,698 | 35,635,698 | 0 |
| Resources/UpstreamCharts | 858,359 | 858,386 | +27 |
| Resources/claudecode-color.png | 1,467 | 1,467 | 0 |
| Resources/claudecode-template.png | 10,887 | 10,887 | 0 |
| Resources/codex-color.png | 7,578 | 7,578 | 0 |
| Resources/codex-template.png | 12,675 | 12,675 | 0 |
| Helpers/AiGoodBro Token Core.app | 349,835,757 | 349,835,757 | 0 |
| Entire app | 519,011,040 | 488,952,590 | -30,058,450 |
| DMG | 215,237,522 | 210,224,993 | -5,012,529 |

The executable shrank by **58.56%**, the full app by **5.79%** and the DMG by **2.33%**. Compression and file-system metadata affect the disk image independently of the executable.

## Presentation and I/O

| Production UI source sites | Before | After |
| --- | ---: | ---: |
| Per-call DateFormatter construction | 14 | 0 |
| Per-call NumberFormatter construction | 9 | 0 |
| Per-call ISO8601DateFormatter construction | 0 | 0 |
| Formatter construction on cache miss only | 0 | 1 |
| Direct synchronous reads on the UI thread | 12 | 0 |
| Direct reads on background tasks | 0 | 6 |

These are static counts in `Sources/CodexUsageWidget/UI`, excluding self-tests. The original 12 reads comprised six image loads, three skill file checks, two inventory reads and one provider SVG read. The final six direct sites are three reads in the skill worker and three in the artwork preparation task. Counts include file contents, directory listings, file attributes, readability and resource values. They exclude file writes, bundle URL resolution, path normalization and calls inside other layers. For example, a first managed avatar load can still read through the asset store. The store caches up to 64 bitmaps and invalidates explicit removals.

The shared date and number caches use configuration keys and bounded storage. Published formatters are read-only. ISO 8601 helpers serialize access and preserve the original fractional-second parsing order. Credit balance grouping retains exact string arithmetic. Presentation filters format each date bound once.

A release-mode Foundation probe compared UTF-8 output across seven locales and four time zones, including DST boundaries. All 539 numeric and 1,960 date comparisons matched. Three trials of 5,000 date-and-number pairs each had median wall times of 531.32 ms with fresh formatters and 18.67 ms with cache lookups. This probe measures formatting in isolation. Whole-app CPU consumption, frame timing and battery impact were not measured.

Home countdowns now schedule 60 seconds at or above one hour remaining, 30 seconds from 120 seconds up to one hour, and one second below 120 seconds. They include the exact deadline and then stop. In an hour entirely outside the last hour before reset, this means 60 scheduled intervals in place of 3,600. Other countdowns retain their existing cadence. The running arc uses the existing hover check for panel visibility, active Space, minimization and occlusion. Collapse and Reduce Motion pause animation.

The app prepares bundled icon bytes, provider SVG sources, recommendations and the validated palette catalog on a detached task before drawing the normal window. This moves some work to startup. An immutable index handles unknown IDs without growing a list of misses. A disposable artwork probe verified five bundled images, 61 SVGs, 10,000 misses and three reused rasterizations after replacing the fixture directory. Palette views reuse the exact SVG bytes already validated. Skill packages are cached by recommendation. Inventory imports reread a bounded regular file after explicit selection, then check cancellation and thread identity. Avatar imports decode only the bounded bytes they inspected.

## Freshness and stability

Magpie's paired and standalone cards use the home timeline for the read label and remaining quota. An explicitly previous reading stays previous. Otherwise staleness begins strictly after 1,800 seconds, on the next minute tick. Stale percentages are withheld. The fixture uses a fixed clock before, at and after the boundary and covers missing timestamps and deferred readings.

| Area | Finding and action | Verification |
| --- | --- | --- |
| UsageStore and AppSettings | Reviewed 57 and 41 published properties. Guarded unchanged selection, runtime, profile, lifetime, settings, authorization and task updates. Retained admission checks, reconciliation and high-water persistence. Stop cancels automatic work and detaches task callbacks. Timers, file sources and observers have teardown safeguards. Expired cooldowns and removed profile limits are retired. | Ten repeated selection and settings cycles emitted zero changes. Two real preference changes emitted two. Statistics, reset-credit and first-run tests passed. |
| Local proxy | Reuse one ordered row projection per publication. Check the run ID after quota timer suspension and cancel pending display work on confirmed termination. Existing bounded message parsing, lease cleanup and ordering policy remain in force. | Host, cleanup, responsive stop, forced exit, automatic recovery, cross-language and race tests passed. |
| Provider proxy | A cancelled startup cannot stop a later run or replace an explicit stop with failure. Obsolete revocations are retired after invalidating the run. Failed removals stay protected. | Native cancellation, revocation, large-snapshot, private-pipe and Go race fixtures passed. |
| Token Monitor desktop | Recheck the child and socket after an open request. Skip duplicate unavailable states. Complete device-ID setup before acquiring sockets. Search only newly received bytes while keeping the existing deadline and size ceiling. | Lifecycle cases cover shutdown, failed setup, disconnected polls and bounded replies. |
| Edge dock | Cancel refresh work on teardown, reject late completions, prune removed card heights and stop rendering hidden arcs. | Native pause checks, registration, state and navigation tests passed. |
| AiGoodMeeting 4.0 | No change needed. Reads close descriptors, reject symbolic links and cap JSON at 256 KiB and Markdown at 8 MiB. The inbox retains at most 4,096 candidates and selects up to 32 recent entries plus latest. | Synthetic bridge fixtures passed. No live meeting app was opened. |

## Packaging experiments

The following isolated arm64 builds use identical archived Swift sources from `a1fd142`. Each executable was ad-hoc signed for measurement. These experiments separate compiler and linker effects from changes to the product.

| Build | Signed bytes | Signed bytes after strip -x |
| --- | ---: | ---: |
| Ordinary -O | 50,855,984 | — |
| -O with dead stripping | 48,674,992 | 21,169,968 |
| -O with dead stripping and whole-module optimization | 47,689,440 | 21,115,536 |

Whole-module optimization saved another 54,432 bytes after stripping at a compile time of 4m55s versus 1m21s with the ordinary optimized build in this run. The release keeps ordinary optimization, linker dead stripping and `strip -x` before signing. It produces a UUID-matched dSYM in the build directory outside the app. `dwarfdump --verify` passed and `atos` resolved a stripped address to a Swift source line using that file. Retain the matching dSYM for crash analysis. Debug builds skip the release stripping step.

All runtime components remain present. Every regular file matched the archived release by SHA-256 in LocalProxy (7), AntigravityProxy (11), TokenMonitorEngine (1,055) and Token Core (354). The 27-byte increase in UpstreamCharts comes from the existing home-dashboard.css in the starting commit. The archived app predates that change. The engine receipt is byte-identical. The desktop receipt differs only in its output directory. Companion Hub retains all six display codes using existing alias digests in the service. Its source inventory hashes were refreshed for the two changed files.

## Verification scope

The local macOS job used arm64 macOS 27.2.1, Xcode 27.1, Swift 6.4, Node 22.24.0 and Go 1.27.5. Hosted CI selects macOS 15, Xcode 26.3 and the Go version in the local proxy module (1.26.10). The local run reused a checksum-verified read-only desktop image and the pinned offline cache. No GitHub job was submitted.

Strict Swift lint, build, runtime checks, all 36 app self-tests, the remaining Makefile fixtures, all macOS workflow test commands and supplementary checks passed locally. Coverage includes all three dashboard scripts with Chromium available, update and onboarding behavior, the memory risk gate, macOS compatibility, both proxy vet and race suites and Hub race tests. Synthetic fixtures used isolated files, defaults and disposable helper processes. Real accounts, installed apps, live proxy traffic, real notifications, interactive Space changes and production credential operations were not exercised.

The ad-hoc signed app passed deep strict signature checks before packaging and on the read-only mount. The disk image passed verification. Version, build, architecture, file hashes and symlink targets matched on the mount. The checksum was rechecked after unmounting.

The full tracked-tree scan found zero occurrences of the three restricted local identifiers, down from one. The same identifiers were absent from the app and dSYM. The signed app has 15 inherited domain matches across three files, down from 19 across the same three files. The baseline has 55 restricted-domain occurrences in 28 tracked files, including pinned desktop code, existing link contracts and Windows sources. Those references remain unchanged. Added lines and the commit message contain zero new occurrences. The full repository therefore does not meet a zero-domain requirement.
