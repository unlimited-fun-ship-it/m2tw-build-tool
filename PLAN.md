# REX/M2EX Build Pipeline - Implementation Plan (v2)

**Status:** Stages 1-5 complete. Stage 4's live runs built and published both games; the current
latest is a verified Retail build with `.xdb` files. Stage 5 adds the menu, cleanup command,
32-test Linux-only suite, runbook, share-kit builder, and desktop launcher. A full clean-Windows
provisioning test remains.
**Last updated:** 2026-10-29 (Australia/Perth)
**Supersedes:** planning-session plan v1 (`session-cc7b9716-d59b-4dff-a66a-020ad5c34585`).
v1 assumed a single M2TW product and predated the dual-game source inspection and the Stage 1
implementation. This document is the authoritative plan for the pipeline in
`$HOME/m2tw-build-tool/`.

---

## 0. Change log - what v2 corrects

| # | v1 assumption / gap | Verified reality (2026-10-28) | v2 adjustment |
|---|---|---|---|
| 1 | The repo was described as the "m2tw engine" with one product. | One unified repository ("M2TW/RTW Resurrected") builds **two games**: `romans.sln` -> **REX** (Rome: Total War) and `medieval2.sln` -> **M2EX** (Medieval II). | Both halves are first-class. Import validation, state records, packaging, and artifact publishing are dual-game. |
| 2 | Target names were loose (`all`, `romans`, `medieval2`). | Authoritative mappings exist in `build.py` / `util/deploy_to_steam.py`: `rtw` -> romans/REX/`data_rtw`/REX.7z/appid 4760; `m2` -> medieval2/M2EX/`data_m2tw`/M2EX.7z/appid 4700. | Explicit target table (section 2.1); config values and CLI aliases. |
| 3 | Validation only required `romans.sln` + `medieval2.sln`. | A usable source must also contain both non-empty data trees (`data_rtw`, `data_m2tw`) and `runtime/`. | `REQUIRED_SOURCE_FILES` / `REQUIRED_SOURCE_DIRS`; state records per-target data counts/sizes. |
| 4 | Source sizes/commits were estimates (17,365 files snapshot). | The current downloaded source is 17,771 files / 2,561,736,399 B with a distinct fingerprint and 992 + 1,808 data files. | Actual figures recorded in section 2; legacy snapshot kept as the base commit. |
| 5 | v1 said CI builds **Debug**. | Current `.github/workflows/build.yml` is a **nightly Retail tester** workflow: builds NvTriStrip per solution, builds both solutions in `Retail`, then `py build.py all` -> unsigned `REX.7z`/`M2EX.7z` -> rolling nightly prerelease. | Stage 3 mirrors upstream packaging; Debug remains the local smoke config, not the CI parity claim. |
| 6 | Stage 3 planned a fully custom packaging layer. | The repo already has the authoritative packager `build.py` (exe + xdb + `runtime/` + modder `tools/` + `steam_appid.txt` + per-game data tree -> `REX.7z`/`M2EX.7z`). | Prefer `build.py` for packaging; keep a native-archive fallback only if Python/7-Zip are unavailable on the guest. |
| 7 | Only Debug/Release/Retail were documented. | The solutions support `Fast`, `Debug`, `Debug-san`, `Release`, `Bench`, `Retail` (`+ Bench-clang`, `Retail-clang`). | Config table updated; pipeline exposes Debug/Release/Retail initially and records the full list. |
| 8 | Stage 1 was a plan only. | Stage 1 is implemented and verified: import/validate/guard/seed+delta/doctor, real imports, `/tmp` round-trip, audits. | Stage 1 moved to "complete" with evidence (sections 7 and 13). |
| 9 | Re-imports would append a new commit every time. | Re-importing identical content is now idempotent (reuses commit/bundles/tree); `--check-only` validates without writing. | Documented as the supported import contract. |
| 10 | The build guide and kit README-FIRST said "Debug matches CI". | Contradicted by the current nightly Retail workflow. | Both notes corrected; this plan records the correction. |
| 11 | The guest repo was assumed on drive `D:` (`D:\m2tw`, pipeline root `D:\m2tw-ci`). | Actual build volume is **F:**; repo is `F:\m2tw` (the bootstrap ISO temporarily took `D:`). | Config, doctor, and plan now use `F:/m2tw` and `F:/m2tw-ci`. |
| 12 | A simple one-shot SSH bootstrap was assumed. | Windows Update stalled installing the OpenSSH optional feature, and the first run crashed while formatting its report. | The ISO now prefers a bundled, checksum-verified public OpenSSH package; the report/version capture and read-only-copy bugs are fixed. |
| 13 | The guest toolchain was assumed complete. | Preview MSVC marker and 7-Zip are **missing**; NuGet is at `F:\tools` but not on the default PATH; Git, Python 3.15, SDK, vcpkg, and caches are present. | Stage 3 preflight must resolve these (install Preview/7-Zip or use the documented fallbacks). |
| 14 | Stage 2 was pending. | Stage 2 is complete: key-only SSH verified after a cold headless start; VM left running headless. | Section 8 records the outcome; next actions move to Stage 3. |
| 15 | 7-Zip was missing. | Official 7-Zip 26.05 MSI installed in the guest (`C:\Program Files\7-Zip\7z.exe`); size/hash/provenance recorded. | `build.py` packaging path is available; the native zip fallback remains for offline cases. |
| 16 | Preview MSVC toolset marker missing. | The installed stable v145 toolset is 14.52.37025; the Preview marker/component is absent. | Explicit **stable-toolset fallback** selected and recorded by `build.ps1` (`-RequirePreviewToolset` available). First build will validate vcpkg ABI compatibility. |
| 17 | Stage 3 was not started. | `apply-bundle.ps1` and `build.ps1` are implemented and parse-checked; `F:\m2tw` was seeded in place at `7375dfe6d77b` (clean, 17,771 tracked files, caches preserved); `build.ps1 -PreflightOnly` passes. | Stage 3 moved to "in progress". |
| 18 | Build through the kit wrapper was assumed reliable. | The kit-wrapper path intermittently failed on `lua.hpp` even though the vcpkg include path existed; direct MSBuild with the same properties succeeded. | `build.ps1` now invokes MSBuild directly (with `/nr:false` and explicit `VcpkgInstalledDir`); the kit script remains a documented fallback. |
| 19 | The stable-toolset fallback was unvalidated. | Debug REX and Release both-games builds succeeded with stable v145 14.52.37025 and the existing vcpkg cache. | Stable-toolset fallback is accepted for this source; Preview remains optional. |
| 20 | Artifacts/packaging were unverified. | `REX-Debug.7z`, `REX-Release.7z`, and `M2EX-Release.7z` were produced by `build.py`, SHA-verified, listed, and commit-stamped (`7375dfe6`). | Stage 3 build/package acceptance passes for Debug+Release; Retail remains optional. |
| 21 | Only the running VM existed. | Live pre/post snapshots were taken and a full powered-off clone (`windows11-stage3-backup-20261028T1436Z`) was created. | A spare VM exists. |
| 22 | The spare clone contained build outputs/artifacts and source archives. | The clone was cleaned: no `bin`/`obj`/`release*`, no outbox/inbox/logs/state, no REX/M2EX binaries or packages, and no `m2tw-2022.zip`/`m2tw-2022`/`F:\src.zip`; toolchain, vcpkg/NuGet caches, source repo and scripts were kept. Old snapshots were purged. | The clone is a clean builder image, not an artifact backup. |
| 23 | Standard zero-fill/compaction needed more temporary host space than available. | Zero-filling the old 120 GiB build VDI grew it toward capacity and filled the host; that attempt was aborted and deleted. | Rebuilt from a machine-mode clone (no snapshots) with a fresh right-sized 40 GiB build disk; total ~67 GiB, no huge zero-fill, clone preflight passes. Host has ~119 GiB free. |
| 24 | A fresh Windows machine had no way to install the prerequisites; the pipeline assumed a pre-provisioned guest. | Added `pipeline/guest/provision-and-build.ps1` + `INSTALL-AND-BUILD.cmd` + `PROVISION-BUILD.md`: installs VS 2026 C++/SDK, Git, Python, 7-Zip, NuGet, bootstraps vcpkg/NuGet, stages a source zip/folder, then invokes `build.ps1`. | CheckOnly, skip-install preflight, folder and zip staging (including synthetic git commits) were tested on the existing guest; a full clean-Windows install remains to be exercised. |
| 25 | Stage 4 was not implemented; every build required manual host steps. | Added `pipeline/rex-build.sh` (import/seed-delta/transfer/apply/build/fetch/verify/publish, flock, up-to-date skip) and `pipeline/rex-status.sh` (read-only text/JSON status). | Dry-run and status validated without starting the VM; live build/publish deferred by request. `--format both` remains unsupported; `--pdb` is limited to the native zip path. |
| 26 | First live Stage 4 run built both games but failed verification. | `REX.exe` embeds the 8-character short hash (`7375dfe6`); the verifier searched the 12-character `7375dfe6d77b`. | Verifier fixed to use the 8-character stamp with the longer form as fallback. The build itself was successful; no run was published. A live retry remains. |
| 27 | Second live Stage 4 run also built both games but failed verification again. | The verifier counted only archive `data/` entries (880) and compared that with the whole `data_rtw` tree (992); build.py copies `data_rtw`/`data_m2tw` contents to the archive root, not only `data/`. | Replaced the partial-count check with an exact source-data file-membership check using the import tree. Validated against the actual second-run packages: 7z OK, commit/appid OK, 992/1808 files present. No run published yet. |
| 28 | Third live Stage 4 run built both games but a transient SSH MAC error aborted the outbox fetch; retention/cleanup also needed tightening. | Added 3-attempt retries for scp transfers, set `RETENTION_RUNS=1`, and prune old guest outboxes at run start and after publish. | Fourth live run succeeded: verified, published `runs/20261029T100228Z-be0f0d/`, updated latest/state/index, pruned all older builds, VM powered off. Stage 4 complete. |
| 29 | Stage 5 was not implemented. | Added `rex-menu.sh`, `rex-cleanup.sh`, `pipeline/tests/linux-only.sh` (32 isolated tests), `pipeline/RUNBOOK.md`, `pipeline/make-share-kit.sh`, and the optional `rex-menu.sh` terminal menu; synced README/PLAN and the workspace/kit build guides. | All 32 Linux tests pass. Stage 4 retention is newest-only, with automatic guest-outbox pruning. |
| 30 | The first Retail verification rejected M2EX despite a real `.xdb`. | `archive_has` used `grep -q` under `pipefail`; the early pipe close turned a real match into a failure. Fixed by draining the listing before grep. | Retail run `20261029T105117Z-13cef6` verified and published: REX.xdb/M2EX.xdb present, unsigned (no cert), newest-only retention removed the older Release run. |
| 31 | New source ZIPs overwrote each other in `incoming/`, and directory-only imports had no retained tree for data verification. | Successful staged ZIP imports now rename to `m2tw-2022-<commit12>.zip`; the verifier falls back to the exact import-repo commit file list when `tree_dir` is null. | Added regression coverage (32/32 tests pass). Verified fallback lists 992/992 REX and 1808/1808 M2EX data files; manual fixture confirmed the rename. |
| 32 | Clone imports had no retained tree/import repo, so data verification failed; `rex-status` also crashed on a seed-only bundle state. | Clone imports now record the clone checkout as `source.tree_dir`; status treats null seed/delta objects as empty. | Re-imported clone state (tree_dir recorded) and dry-run passed. Added clone-tree regression coverage; 32/32 tests pass. |
| 33 | Retention deleted the saved build of a branch whenever another branch was built (newest-run-only), so old-branch builds had to be rebuilt to test them. | Added branch labels (`--branch` on import/build, derived from the source name otherwise), recorded as `source.branch`; retention now keeps the newest run overall **plus the newest run of every branch** (`pipeline/lib/runs.py`), and exposes `branches/<branch> -> ../runs/<run-id>` + `branches/index.tsv`. `index.tsv`/`state.json` migrated to the branch column, status/menu show branch builds. | 44/44 isolated tests pass (12 new: label derivation, importer/build `--branch`, per-branch retention, branch links, rebuild-replaces-saved-build, dry-run safety, legacy migration). Existing artifacts root migrated: current build recorded as `family-tree-kin-marriage`. |
| 34 | Windows guest outbox retention was branch-blind (kept only the newest run), so testing a feature branch evicted the main 2022 build from the guest. | Host retention now keeps one published build per branch; guest outbox pruning is branch-aware via `GUEST_RETENTION_BRANCHES` (default `2022`, `*` = all, comma list, empty = none) / `--guest-branches` and the new `pipeline/guest/prune-outbox.ps1`. | 53/53 isolated tests pass (9 new: guest keep decisions for default/all/configured/none, invalid list rejection, build/cleanup wiring). |

---

## 1. Goal and success criteria

**Goal:** one local-source command drives an unattended Windows-VM build of **both** games and
publishes verified, provenance-stamped packages containing the executables, shared runtime DLLs,
and the matching game data - without the pipeline ever touching GitHub or storing account data.

Success criteria:

1. `rex-import-source.sh` accepts a local clone, ZIP, or directory; rejects anything that is not
   the complete dual-game source; writes seed/delta bundles plus a dual-game source record.
2. `rex-build.sh --source <path> --config <Debug|Release|Retail> --target <all|rex|m2ex>` (future
   Stage 4) exits 0 and publishes a run directory containing `REX-<config>.7z`,
   `M2EX-<config>.7z`, `manifest.json`, `SHA256SUMS`, and logs.
3. Each package contains: the correct exe (`REX.exe` / `M2EX.exe`), `runtime/`, the matching data
   tree (`data_rtw/` / `data_m2tw/`), and the upstream packager extras (`steam_appid.txt`,
   `tools/`); Retail packages additionally contain the `.xdb`.
4. `git_version.h` and the exe watermark contain the imported commit, not `unknown`.
5. Re-running the same source exits 0 "up-to-date" without a rebuild; a new source produces a
   thin delta and a rebuild.
6. Failures leave the previous `latest` untouched and print an actionable error.
7. No account data or access material appears in scripts, state, logs, or packages;
   `share_audit` stays clean.
8. A cold, headless VM start reaches key-only SSH at the Windows lock screen (Stage 2) -
   **met 2026-10-28**.

---

## 2. Verified facts (2026-10-28)

### 2.1 The two products built from one tree

| Field | REX (RTW) | M2EX (M2TW) |
|---|---|---|
| Game | Rome: Total War | Medieval II: Total War |
| Solution | `romans.sln` | `medieval2.sln` |
| Project | `romans.vcxproj` | `medieval2.vcxproj` |
| Binary | `bin\romans\<Config>\REX.exe` | `bin\medieval2\<Config>\M2EX.exe` |
| Game data | `data_rtw/` | `data_m2tw/` |
| Package | `REX.7z` | `M2EX.7z` |
| Steam app id | 4760 | 4700 |
| build.py target | `rtw` | `m2` |
| build-kit target | `romans` | `medieval2` |

Shared across both: `runtime/` (49 files), `assets/`, `external/`, `src/`, `tools/`, plus the
modder tools produced by `medieval2.sln` (`pack.exe`, `pack7z.dll`) that `build.py` includes in
both packages.

Build configurations (both solutions): `Fast`, `Debug`, `Debug-san`, `Release`, `Bench`, `Retail`,
plus `Bench-clang` and `Retail-clang` variants. Only x64 exists.

### 2.2 Upstream build and packaging behaviour (authoritative)

- `.github/workflows/build.yml`: nightly Retail tester workflow.
  - Resolves the exact MSVC toolset (Preview marker first).
  - Bootstraps vcpkg, restores `vcpkg_installed` cache.
  - Builds `NvTriStrip` explicitly into each solution's output tree, then builds
    `medieval2.sln` and `romans.sln` in `Retail` with command-line MSBuild.
  - Runs `py build.py all` (no `--build`) to assemble and archive `M2EX.7z` and `REX.7z`.
  - Publishes unsigned rolling nightly prerelease assets named
    `M2EX-nightly-<date>-<sha>.7z` / `REX-nightly-<date>-<sha>.7z`.
- `build.py` (repo root, unified packager):
  - Default config: `Retail`; `-r/--release`, `-D/--debug`, `-c/--clang`, `-b/--build`,
    `-d/--dir`, `-p/--pack`, `-s/--steam`.
  - Packaging copies: exe; `.xdb` for Retail; contents of `runtime/`; modder `tools/`
    (`pack.exe`, `pack7z.dll`, `install_7zip_plugin.ps1`) from `bin/medieval2/<cfg>`;
    `steam_appid.txt` (`4700` or `4760`); then the matching `data_*` tree entries.
  - Writes release dirs `release/` (M2EX) and `release_rtw/` (REX), then archives with
    `C:/Program Files/7-Zip/7z.exe` (`-mx=5 -mmt=on`).
  - Requires Python 3 and 7-Zip on the guest; warns if the modder tools or `.xdb` are missing.
  - Retail signing is best-effort and checks the signing thumbprint; CI ships unsigned.
  - Warns when `descr_ex.txt` / `descr_caps_ex.txt` are missing from either data tree.
- Build kit `build-rex-m2ex.cmd` (next to the build guide):
  - `build-rex-m2ex.cmd <Config> <Target>`, Config `Debug|Release|Retail|Fast`, Target
    `all|romans|medieval2`; locates MSBuild via vswhere; checks the Preview toolset; builds
    prerequisites and both solutions. No packaging and no persistent log.
- Checkout hygiene: `core.autocrlf=false`, `core.longpaths=true`; guest repo path should stay
  short and space-free (`F:\m2tw` in the current VM).

### 2.3 Imported source snapshots

| | Legacy snapshot | Current downloaded source |
|---|---|---|
| Input | `$HOME/.local/share/m2tw-builds/vm-disks/m2tw-src.zip` | `incoming/m2tw-2022.zip` |
| Archive SHA-256 | `afcbd32cef94d068d00e064d7fd7e162e2b4a335b363a7dba856f4882c60b057` | `5b2a29a7f91d26b0dcbe9c30ac16920f4acbc3e05fe781d016ee895ef975a7bd` |
| Files | 17,365 | 17,771 |
| Uncompressed bytes | 2,373,862,871 | 2,561,736,399 |
| Fingerprint | `121f12a4f13331ea716099bbc26f5742c97feee5a5b4325138e30523f7eeba14` | `5253feedbed5a70a487f1a94b64eaefc1e30b8481bbb48b56b5bc1a6a644fef7` |
| Synthetic commit | `16df04b4936697887cb4d719fda3410dc8a277c9` (import/1) | `7375dfe6d77bd5bcf0e3b63e5011fa5477dee6e3` (import/2, parent = import/1) |
| Retained tree | `src/import-0001/` | `src/import-0002/` |
| Max relative path / guard | 150 chars; clean | 150 chars; clean |

The current ZIP has a single wrapper directory; the import script handles flat and
wrapper-directory archives. The unpacked copy of the same ZIP was validated with `--check-only`
and has the **identical fingerprint**, so directory mode is proven against the real tree.

### 2.4 Per-game data sizes (latest source)

| Path | Files | Bytes |
|---|---|---|
| `data_rtw/` (REX) | 992 | 317,307,217 |
| `data_m2tw/` (M2EX) | 1,808 | 553,451,176 |
| `runtime/` (shared) | 49 | 31,173,165 |
| Total game data | 2,800 | 870,758,393 |

Legacy snapshot for comparison: `data_rtw` 610 files / 129,707,647 B; `data_m2tw` 1,805 files /
554,018,316 B. The REX data tree changed substantially between the snapshots (610 -> 992 files);
the delta between the two imports touches 657 files.

### 2.5 Current bundles

| Bundle | Size (bytes) | SHA-256 |
|---|---|---|
| `bundles/m2tw-16df04b49366-seed.bundle` | 836,962,618 | `c8a660e684a74900e455bcd60a08d86c48ba7696ed1f8d5ff0cc8f8943572f21` |
| `bundles/m2tw-7375dfe6d77b-seed.bundle` | 927,610,067 | `b73320cbfd96e6537d09764ba42b69a850937158584f0dd4b8654e9640bc8910` |
| `bundles/m2tw-7375dfe6d77b-delta-from-16df04b49366.bundle` | 91,007,428 | `2834cc82a83759c7ace3af6aa0c579ab3fe218653ba19c0648f8707088d00a81` |

The delta is 9.8% of the seed, well under the 80% fallback threshold.

### 2.6 Host and VM facts (after Stage 2)

- Host: Linux, git 2.43, Python 3.12, OpenSSH 9.6, VirtualBox 7.0.16, `genisoimage`, `unzip`,
  `zip`, `7z`, `flock`; ~250 GiB free on `$HOME`.
- VM `windows11`: 8 vCPU, 12,288 MiB RAM, EFI, NAT, no Guest Additions, no snapshots.
  Stage 2 left it **running headless**. The only runtime VM config is the non-persistent
  `rex-ssh` NAT forward, which disappears when the VM stops.
- Guest identity: hostname `WINDOWS-BUILDER`, account `BUILDER\builder` (administrator rights
  confirmed over SSH).
- SSH: OpenSSH_for_Windows_9.5p2 at `C:\Windows\System32\OpenSSH\sshd.exe`; service
  Automatic/Running; key-only `publickey` authentication; interactive authentication disabled;
  allowed user `builder`; ED25519 host key
  `SHA256:uOUMZ7S8p7vzgGwXQuFYw+V9xqsEC9/4ah5ludtke/4` matches the host pin. Bootstrap and
  hardening reports/logs live in `C:\ProgramData\m2tw-ci\`.
- Volumes: `C:` system 78.9 GiB; `F:` build volume `M2TW_BUILD` 120 GiB with ~95.6 GiB free;
  `E:` kit ISO (SATA port 3). The bootstrap ISO is detached; during bootstrap it temporarily
  occupied `D:`.
- Guest repo: `F:\m2tw` was **seeded in place** by `apply-bundle.ps1` during Stage 3:
  `.git` on branch `2022`, HEAD `7375dfe6d77bd5bcf0e3b63e5011fa5477dee6e3`, worktree clean,
  17,771 tracked files, no remotes. The build caches (`bin/`, `obj/`, `packages/`,
  `vcpkg_installed/`, `vcpkg/`) were preserved; ~93.7 GiB free on `F:`.
- Guest toolchain: Git 2.55 at `C:\Program Files\Git\cmd\git.exe`; Python 3.15; vswhere +
  Windows SDK 10.0.26100.0; vcpkg at `F:\m2tw\vcpkg\vcpkg.exe`; `packages/` and
  `vcpkg_installed/` caches present; NuGet at `F:\tools\nuget.exe` (not on the default PATH);
  **7-Zip 26.05 installed** at `C:\Program Files\7-Zip\7z.exe`; `tar.exe` available for the
  native archive fallback. The Preview MSVC toolset marker is missing; the **stable v145
  toolset 14.52.37025 fallback is explicitly selected** and recorded by `build.ps1`.
- `VBoxManage startvm` works as the normal host user; no sudo needed.

### 2.7 Stage 1 outputs

- Host layout: `$HOME/m2tw-build-tool/{pipeline,incoming,src,bundles,logs,bootstrap,state}`.
- Source records: `state/source-0001-16df04b49366.json`, `state/source-0002-7375dfe6d77b.json`,
  `state/source-latest.json`.
- Import repository: `src/import-repo.git` (branch `2022`, linear synthetic import history,
  `fsck` clean).
- Logs: `logs/import-legacy.{stdout,stderr}`, `logs/import-latest.{stdout,stderr}`.

### 2.8 Stage 3 progress (2026-10-28)

- Guest scripts implemented and parser-checked: `pipeline/guest/apply-bundle.ps1`,
  `pipeline/guest/build.ps1`, `pipeline/guest/check-syntax.ps1` (also copied to
  `F:\m2tw-ci\bin\` and `C:\ProgramData\m2tw-ci\bin\`).
- Seed applied: bundle `bundles/m2tw-7375dfe6d77b-seed.bundle` (SHA-256 `b73320cb...`) to
  `F:\m2tw`; guest state in `F:\m2tw-ci\state\guest-head.json`.
- Preflight: `build.ps1 -RunId stage3-preflight-debug-rex -Config Debug -Target rex -PreflightOnly`
  returned 0; toolset `stable-fallback 14.52.37025`, packaging mode `build-py`,
  MSBuild + SDK + Git + Python + 7-Zip + NuGet detected.
- **Builds completed:**
  - `debug-rex-20261028T140038Z` (Debug/REX): `REX.exe` 59.5 MiB, package `REX-Debug.7z`
    123,995,979 B, SHA-256 `5d1af3d3...6a4413cd`.
  - `release-all-20261028T140558Z` (Release/all): `REX.exe` 38.1 MiB, `M2EX.exe` 52.3 MiB;
    `REX-Release.7z` 123,729,904 B (SHA-256 `4bfc3a68...`), `M2EX-Release.7z` 273,314,726 B
    (SHA-256 `c96e461d...`).
  - Both executables carry `development x64 7375dfe6`; packages pass `sha256sum -c`, 7z integrity,
    and content checks.
- Host artifacts: `$HOME/.local/share/m2tw-builds/runs/<run-id>/<run-id>/`;
  `latest` points at the Release run.
- Record: `state/stage3.json`; logs `logs/stage3-*.log`.

### 2.9 VM safety copies

- Live snapshots on the original VM: `pre-stage3-build-20261028T133357Z` and
  `post-stage3-build-20261028T143613Z`.
- Clean builder clone: `windows11-clean-builder-20261029` (UUID
  `c8ad0b07-027f-4bc3-bf63-722cfde29196`), powered off, registered, ~67 GiB total (60 GiB system
  VDI + 7.1 GiB used on a right-sized 40 GiB build VDI); SSH forward 2224. It contains the
  VS/SDK toolchain, vcpkg/NuGet caches, seeded source repo (`F:\m2tw`, clean HEAD `7375dfe6`),
  and `F:\m2tw-ci\bin` scripts. It has **no** REX/M2EX build outputs or packages, no
  outbox/inbox/logs/state, and no `m2tw-2022.zip`/`m2tw-2022`/`F:\src.zip`. Only snapshot is
  `clean-builder-base-20261029`; clone build preflight passes with 33 GiB free on F:.
- Original VM was shut down cleanly after saving outbox/evidence, then restarted headless with
  key-only SSH. It retains the Debug/Release builds and its pre/post build snapshots.
- Host disk is ~119 GiB free on `$HOME` and ~273 GiB on `/`; one clean builder clone is retained.
- The standard zero-fill/compaction attempt was aborted because it grew the old VDI toward
  capacity and nearly filled `/`; rebuilding with a fresh build disk achieved the space goal safely.
- Restore notes: `state/vm-backups.json`.
- At the end of the session both VMs were powered off at the user's request; restart the original with
  `pipeline/rex-vm.sh start headless`.

### 2.10 Fresh-Windows provisioner

- `pipeline/guest/provision-and-build.ps1` is the fresh-machine entry point:
  installs Git 2.55, Python 3.15, 7-Zip 26.05, NuGet, Visual Studio 2026
  Community (NativeDesktop, VC x64, Windows SDK 10.0.26100.0, ATL/MFC), and
  bootstraps vcpkg/NuGet.
- Accepts `-SourceZip` or `-SourceDir`; finds a nested source root, validates
  both solutions/data trees/runtime, and creates a deterministic synthetic git
  commit if the source has no `.git`.
- Invokes the existing `build.ps1`; supports `-CheckOnly`, `-SkipInstall`,
  `-PreflightOnly`, `-SkipBuild`, `-SkipVcpkg`, and path/VS overrides.
- Documented in `pipeline/PROVISION-BUILD.md`; launcher
  `pipeline/guest/INSTALL-AND-BUILD.cmd` self-elevates.
- Tested on the existing guest: CheckOnly, skip-install preflight, source
  folder/zip staging and synthetic commit. Full clean-Windows install is the
  remaining validation.

---

## 3. Decisions and assumptions

| Decision | Choice | Rationale |
|---|---|---|
| Source acquisition | Local clone/ZIP/directory only; no GitHub authentication or network fetches | User downloads the private source manually; pipeline must never need repo access |
| Source ref | `2022` | Repo's branch name and CI default |
| Synthetic commits | Fixed metadata, parent = previous import, reused when content is unchanged | Deterministic, traceable, idempotent; clone mode preserves the real commit instead |
| Import contract | Whole dual-game tree in one commit/bundle | Both games build from the same checkout; splitting would duplicate transfer and complicate provenance |
| Build target selection | `all` (default), `rex`, `m2ex`, with aliases `romans|rtw` and `medieval2|m2` | Matches both the build kit and `build.py` vocabularies |
| Default config | `Release` for pipeline runs; Debug for smoke tests; Retail for ship/nightly parity | Upstream nightly ships Retail tester packs; Debug is the practical first-build config |
| Packaging | Prefer repo `build.py` (canonical `REX.7z`/`M2EX.7z`) | Reuses upstream logic incl. `tools/`, `steam_appid.txt`, runtime, xdb, signing checks |
| Package fallback | Stage a custom tree and zip it (`Compress-Archive`) only if Python/7-Zip are absent | Keeps the pipeline usable, flagged as degraded (may lack upstream extras) |
| PDBs | Not packaged by default | Size/private source paths; upstream packager has no PDB step |
| Guest repo | Existing `F:\m2tw` seeded in place | Preserves multi-hour caches and prior build outputs |
| SSH | Key-only, one-time user-run bootstrap; runtime NAT rule only | Keeps current Windows auth; no persistent VM config changes |
| VM launch | Headless after bootstrap; doctor never starts the VM by default | Safer preflight; orchestration starts it only when asked |
| VM state | Leave running after a build unless `--stop` | Faster repeat runs |

Assumptions (confirmed during Stage 2 where possible):

- Windows account is `builder` and is an administrator (confirmed; `VM_USER` is configurable).
- Visual Studio 2026 Insiders is installed; the **Preview MSVC toolset marker is currently
  missing** and must be added before Stage 3 or the build may fall back to the stable toolset.
- Windows SDK 10.0.26100.0, Git, Python 3.15, vcpkg, and NuGet are present (confirmed).
- 7-Zip is **not installed**; Stage 3 must install it at `C:\Program Files\7-Zip\7z.exe` or
  use the native archive fallback.
- Guest `F:` has ~95.6 GiB free for build outputs and packages (confirmed).
- `F:\m2tw` remains the repo path (fresh-install alternative documented if it must move).
- The guest has network access for the first vcpkg/NuGet fetch when caches are incomplete.

---

## 4. Architecture and data flow

```
user supplies source (ZIP / local clone / directory)
        |
        v
rex-import-source.sh  (host, no network)
  - detect clone | ZIP | directory
  - validate dual-game layout (romans.sln, medieval2.sln, romans/medieval2 vcxproj,
    data_rtw, data_m2tw, runtime)
  - Windows-path guard over the exact tree
  - content fingerprint + per-target data metadata
  - ZIP/dir: deterministic synthetic import commit (reuse if content unchanged)
  - clone: real upstream commit, clean-worktree checks
        |
        v
seed bundle (+ thin delta bundle when a base commit is supplied)
        |
        v  scp over SSH (127.0.0.1:2222)
guest inbox F:\m2tw-ci\inbox\<run>\source.bundle + request.json
        |
        v
apply-bundle.ps1 -> F:\m2tw (git init if needed, fetch, reset --hard, clean -fd,
                              verify commit/clean, remove remotes)
        |
        v
build.ps1
  - kit build: build-rex-m2ex.cmd <Config> <Target>
      (prerequisites + medieval2.sln and/or romans.sln)
  - packaging: py build.py <rtw|m2|all> [--release|--debug] [--pack]
      -> REX.7z and/or M2EX.7z (exe + xdb(retail) + runtime/ + tools/ +
         steam_appid.txt + matching data tree)
  - verify git_version.h / exe watermark / package membership / hashes
        |
        v  fetch over SSH
host verification -> runs/<run_id>/{REX-<config>.7z,M2EX-<config>.7z,manifest.json,
                                   SHA256SUMS,build.log,result.json}
        |
        v
latest symlink + retention; status/index update
```

Key invariants:

- The guest only receives content reachable from the imported commit.
- The guest build embeds the imported commit (`src/git_version.h` + exe watermark); an
  `unknown` value is a hard failure.
- Package contents come from the checked-out commit, not from a stale build tree.
- Host publishes atomically and never replaces `latest` with a partial or failed run.
- Re-imports are idempotent: identical source content reuses the same commit and bundles.

---

## 5. Layouts

### Host

```
$HOME/m2tw-build-tool/
  PLAN.md                  # this document
  README.md                # current status + runbook
  pipeline/                # versioned scripts
    config.env
    rex-import-source.sh
    rex-doctor.sh
    lib/common.sh
    lib/winpath_guard.py
  incoming/                # user-supplied source archives
  src/                     # import repository + retained imported trees
  bundles/                 # seed/delta bundles + .sha256 sidecars
  logs/                    # import/doctor/build logs (local only)
  bootstrap/               # Stage 2 ISO staging
  state/                   # source JSON records, latest state

$HOME/.local/share/m2tw-builds/
  runs/<run_id>/           # published per-run artifacts (Stage 4)
  latest -> runs/<run_id>
  legacy/                  # old flat artifacts, untouched
```

### Guest

```
F:\m2tw\                    # repo; .git added by apply-bundle.ps1; caches preserved
F:\m2tw-ci\bin\             # apply-bundle.ps1, build.ps1, build-rex-m2ex.cmd (Stage 3)
F:\m2tw-ci\inbox\<run>\     # source.bundle, request.json
F:\m2tw-ci\outbox\<run>\    # REX.7z, M2EX.7z, manifest.json, result.json, SHA256SUMS, build.log
F:\m2tw-ci\logs\
F:\m2tw-ci\state\           # guest head, build lock, bootstrap report
F:\tools\nuget.exe
```

---

## 6. Components and status

| Component | Location | Status |
|---|---|---|
| `config.env` | `pipeline/config.env` | Done (dual-game target mapping, limits) |
| `lib/common.sh` | `pipeline/lib/` | Done |
| `lib/winpath_guard.py` | `pipeline/lib/` | Done |
| `rex-import-source.sh` | `pipeline/` | Done (clone/ZIP/dir, dual-game validation, synthetic commits, seed+delta, `--check-only`, idempotent reuse) |
| `rex-doctor.sh` | `pipeline/` | Done (host + read-only VM config + optional guest checks; reports both targets) |
| `README.md` / `PLAN.md` | project root | Done (this pass) |
| `make-bootstrap-iso.sh`, generator/guest bootstrap + harden PS1 | `pipeline/`, `pipeline/guest/` | Done (Stage 2) |
| `rex-vm.sh` | `pipeline/` | Done (Stage 2; status/start/stop/ssh/NAT/ISO helpers) |
| `apply-bundle.ps1` | `pipeline/guest/` | Done (used to seed the guest in place) |
| `build.ps1` | `pipeline/guest/` | Done (Debug + Release builds/packages verified) |
| `check-syntax.ps1` | `pipeline/guest/` | Done (helper used for parser validation) |
| `provision-and-build.ps1` + `INSTALL-AND-BUILD.cmd` | `pipeline/guest/` | Done (fresh-Windows installer/builder; CheckOnly/preflight/source-staging tested, full clean install pending) |
| `PROVISION-BUILD.md` | `pipeline/` | Done (fresh-Windows usage and caveats) |
| `rex-provision-build.sh` | `pipeline/` | Done (host runner; check-only tested) |
| `rex-build.sh` | `pipeline/` | Done (Stage 4; live build/publish validated) |
| `rex-status.sh` | `pipeline/` | Done (text/JSON, read-only) |
| `rex-menu.sh`, desktop launcher | `pipeline/` | Done (Stage 5) |
| `rex-cleanup.sh` | `pipeline/` | Done (host + optional guest retention/cleanup) |
| Linux-only regression suite | `pipeline/tests/` | Done (32 tests pass; isolated temp sandbox) |
| `RUNBOOK.md` | `pipeline/` | Done (operations/troubleshooting/exit codes) |
| `make-share-kit.sh` | `pipeline/` | Done (tools-only share kit with manifest/checksums/archives) |

---

## 7. Stage 1 record (complete)

### Delivered

- **`rex-import-source.sh`**
  - Detects clone / ZIP / plain directory; handles flat and single-wrapper archives.
  - Validates the complete dual-game layout via config (`REQUIRED_SOURCE_FILES`,
    `REQUIRED_SOURCE_DIRS`).
  - Runs `winpath_guard.py` over archive names before extraction and over the real tree after.
  - Computes a content fingerprint (sha256 over sorted `content-hash  relative-path` lines) and
    comprehensive per-target metadata.
  - ZIP/dir: staged with `git add -A -f`, committed with fixed identity/dates, branch `2022`,
    parent = previous import; reused when the same fingerprint/tree already exists.
  - Clone: requires the ref checked out, clean worktree, no submodules/LFS/tree symlinks;
    preserves the real commit.
  - Emits seed bundles always and thin delta bundles when `--base` is an ancestor; reuses valid
    bundles; forces seed when the delta is >= 80% of the seed.
  - `--check-only` validates and fingerprints without commit/bundle/state writes.
  - `flock` guard; documented exit codes; state JSON at `state/source-*.json` + latest copy.
- **`rex-doctor.sh`** - read-only host/VM-config preflight; `--vm` guest checks are opt-in and
  skipped unless the VM is running with the Stage 2 bootstrap complete; never starts the VM.
- **`lib/winpath_guard.py`** - case collisions, reserved names, invalid chars, trailing
  dots/spaces, component >255, path >240, traversal, symlinks, duplicates; `zip/tree/list`
  inputs; JSON mode.
- **`lib/common.sh`** - logging, exit helpers, tool checks, atomic writes, run IDs, JSON access,
  config/workdir helpers.
- **`config.env`** - VM/SSH/guest paths plus the dual-game target mapping and source limits.

### Evidence

| Test | Result |
|---|---|
| Shell syntax, `--help`, Python compile, guard unit tests | pass |
| Doctor (host + read-only VM config) | 17 PASS, 3 expected Stage-2 WARN, 0 FAIL |
| Legacy ZIP import | 17,365 files / 2,373,862,871 B; guard clean; synthetic commit `16df04b49366`; seed 836,962,618 B |
| Current ZIP import | 17,771 files / 2,561,736,399 B; guard clean; commit `7375dfe6d77b`; seed 927,610,067 B; delta 91,007,428 B |
| Real seed round-trip in `/tmp` | HEAD matches; 17,365 tracked files; clean; `git fsck` clean |
| Real thin delta on top | HEAD matches; 17,771 tracked files; 657 files changed; clean; `git fsck` clean |
| Negative delta without base | rejected (missing prerequisite commits) |
| Clone mode (fixture) | real commit preserved, clean-worktree enforcement tested |
| Directory/ZIP dual-game validation (fixture + real unpacked source) | pass; real directory fingerprint equals ZIP fingerprint |
| Re-import idempotency | same commits, 2-commit history, bundle SHA-256 unchanged, no duplicate trees |
| `share_audit` on pipeline/state/logs | 0 findings (advisory "not a git repository" only) |
| VM side effects | none; stayed `poweroff`, no config changes, no SSH/NAT changes |

Known Stage 1 limitations (accepted):

- ZIP/dir commits are synthetic (no upstream history or real SHA); clone mode avoids this.
- Existing import commits keep their original message; new commits carry the dual-game message.
- State is a local pipeline record, not yet the published build manifest.
- No automated test suite file yet; Stage 1 acceptance evidence was captured manually.

---

## 8. Stage 2 - one-time SSH bootstrap (complete)

1. Generate an ed25519 key and `known_hosts` entry for `rex-vm`; set
   `HostName 127.0.0.1`, `Port 2222`, `User <VM_USER>`, `IdentitiesOnly yes`,
   `StrictHostKeyChecking accept-new`, keepalives. No account data is stored.
2. `make-bootstrap-iso.sh` stages `bootstrap-ssh.ps1`, `harden-ssh.ps1`, the public key, a
   short README, and an optional pinned OpenSSH fallback ZIP; build an ISO with
   `genisoimage -J -joliet-long -r`.
3. Attach the ISO at SATA **port 1** (port 3 keeps the existing kit ISO). Start the VM with GUI;
   the user logs in once and runs `bootstrap-ssh.ps1` as administrator.
4. Bootstrap script: install OpenSSH Server, enable the service, install the admin key in
   `C:\ProgramData\ssh\administrators_authorized_keys` with SID-only ACLs, add the firewall rule,
   write `C:\ProgramData\m2tw-ci\bootstrap-report.json`, print `SSH READY` and the host-key
   fingerprint.
5. Host verifies key-only SSH at the lock screen; run `harden-ssh.ps1` (interactive
   authentication off, pubkey on, `AllowUsers`, keep the shipped admin match block,
   restart sshd).
6. Detach the bootstrap ISO. Add a **runtime** NAT forward only while needed
   (`controlvm natpf1`); never persist it in the VM config.
7. Acceptance: cold headless start -> `ssh rex-vm true` works at the lock screen; key-only;
   no stored account data; host-key fingerprint pinned; `rex-doctor.sh --vm` passes.

Dependency: none on Stage 1 content; the source and bundles were already ready. The only
interactive step was the user's one-time console login, which is now complete.

### 8.1 Completion record (2026-10-28)

| Item | Result |
|---|---|
| Host identity | ed25519 `~/.ssh/m2tw_vm`; fingerprint `SHA256:h2msquGwei68DSRVMStkjGu2Hx7dpWgc+i2Wc9IMuOw`; alias `rex-vm`; known_hosts pinned |
| Final ISO | `$HOME/.local/share/m2tw-builds/vm-disks/rex-bootstrap.iso`, SHA-256 `771beff042188d5f8b832bbefd7d19adfc1f4550e787be979042a25cc7a5e6f5` (7 files, includes the public OpenSSH fallback package) |
| ISO used for the successful run | `rex-bootstrap-v3.iso`, SHA-256 `6be3d7f8edf2ef1c964c71122ef4636295e676b72c3ac7a6889abb392f6b10b4` |
| Bootstrap | `SSH READY`; report status `ready`; key installed for Administrators with SID-only ACL; firewall rule `REX-M2EX-OpenSSH-Server-TCP22` |
| Hardening | report status `hardened`; key-only authentication; interactive authentication disabled; `AllowUsers builder`; sshd restarted |
| Cold-start acceptance | ACPI shutdown, ISO detached, headless boot -> key-only SSH ready in ~11 s at the lock screen |
| Final VM state | running headless; bootstrap ISO detached; only the runtime `rex-ssh` NAT forward remains |
| Doctor `--vm` | pass=29 warn=2 fail=0 (warnings: Preview MSVC marker, 7-Zip) |

Deviations encountered and fixed:

- Windows Update stalled while installing the OpenSSH optional feature. The install eventually
  completed, and the refreshed ISO now installs the bundled public OpenSSH package first, so
  future bootstraps do not depend on Windows Update timing.
- The first bootstrap crashed while formatting its report because `sshd -V` writes to stderr and
  `$ErrorActionPreference='Stop'` treated it as a terminating error. Version capture now uses a
  redirected process, and the read-only attribute on ISO-copied scripts is cleared.
- The guest build volume is `F:`, not `D:` as assumed in v1. All configs and docs were corrected.

Public fallback provenance: `bootstrap/OpenSSH-Win64.zip`, upstream tag
`10.4.0.0p1-Preview`, SHA-256
`b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957`, recorded in
`bootstrap/OpenSSH-Win64.provenance.txt`. This is a public tooling release only; the pipeline
never contacted the private repository.

Evidence: `state/stage2.json`, `bootstrap/guest-reports/`, `logs/stage2-*.png`.

---

## 9. Stage 3 - guest apply, build, and package (revised for dual game)

### 9.1 `apply-bundle.ps1`

- Verify bundle SHA-256 and `git bundle verify`.
- Initialise `F:\m2tw` as a repo only if `.git` is absent; force `core.autocrlf=false`,
  `core.longpaths=true`; remove all remotes.
- Verify `-Commit` equals the bundle head; `git status --porcelain` must be empty; no remotes.
- Seed in place: `git fetch --no-tags <bundle> refs/heads/2022`; `git reset --hard FETCH_HEAD`;
  `git clean -fd` (no `-x`, preserving `vcpkg_installed/`, `packages/`, `bin/`, `obj/`).
- Copy `build-rex-m2ex.cmd` into the repo root and add it to `.git/info/exclude`.

### 9.2 `build.ps1` preflight (dual-game)

- `F:` free >= 20 GiB (~95.6 GiB available); Git on PATH; MSBuild found via `vswhere`; Preview MSVC marker; SDK
  `10.0.26100.0`; `vcpkg.exe`; `nuget.exe`; `packages/`; no other build lock.
- **Python 3** on PATH and **7-Zip** at `C:\Program Files\7-Zip\7z.exe` for `build.py` packaging
  (fail early with remedies; a native-archive fallback is a degraded mode).
- Expected `medieval2.sln` + `romans.sln`, `data_rtw/`, `data_m2tw/`, `runtime/` under
  `F:\m2tw`.
- Stage 3 currently resolves these: 7-Zip 26.05 is installed; `F:\tools` and
  `C:\Program Files\Git\cmd` are prepended to PATH by `build.ps1`; the Preview MSVC marker
  is still absent, so the **stable v145 toolset 14.52.37025 fallback** is explicitly selected
  and recorded (use `-RequirePreviewToolset` to fail instead). The first build must confirm
  that vcpkg binaries are ABI-compatible with this toolset.

### 9.3 Build phase

- Primary: `build.ps1` invokes MSBuild directly for each requested solution:
  `NvTriStrip` -> `BaseClasses` -> full solution, with
  `/p:Configuration=<Config> /p:Platform=x64 /p:VcpkgManifestInstall=false
  /p:VcpkgInstalledDir=<repo>\vcpkg_installed\ /nr:false`.
- The kit wrapper `build-rex-m2ex.cmd` remains available as a documented fallback. It was used for
  earlier attempts and intermittently failed on the luajit include path; direct MSBuild with the
  same properties succeeded reproducibly, so `build.ps1` uses direct MSBuild.
- Retail ordering (when used): build `medieval2` first (or `all`) so modder tools and
  `makexdb.exe` exist for the REX package and `.xdb` generation. `build.py` warns if tools/xdb
  are missing; a missing `.xdb` for Retail should fail that target's packaging.
- Capture stdout/stderr to `F:\m2tw-ci\logs\<run>-build.log`; fail on non-zero exit.
- Verify `src\git_version.h` contains the requested commit (not `unknown`) and that both
  expected executables exist for the requested target(s).

### 9.4 Package phase (mirror upstream CI)

- Primary: run `py build.py <rtw|m2|all>` (no `--build`; binaries already built):
  - `--release` for Release, `--debug` for Debug, default Retail; `--pack` for non-Retail if an
    archive is wanted; `--dir` for an unpacked release tree.
  - Package contents are the upstream set: exe, `.xdb` (Retail), `runtime/`, `tools/` (from
    `bin/medieval2/<cfg>`), `steam_appid.txt`, matching `data_*` tree.
  - Output: `REX.7z` and/or `M2EX.7z` in the repo root; move them into the outbox.
- Fallback only if Python/7-Zip are unavailable: stage the same layout and zip with
  `Compress-Archive`; mark the result `degraded` in `result.json` (may omit `tools/` /
  `steam_appid.txt` unless the wrapper adds them explicitly).
- PDBs are not packaged. For a debug-symbol archive, add a separate opt-in `symbols.7z`.
- `--steam` is not used by the pipeline (no in-guest deployment).

### 9.5 Verification / acceptance

- Both expected executables exist and are PE64 x86-64.
- `git_version.h` and exe watermark contain the imported (short) commit; no `unknown`.
- `7z t` succeeds; archive listing contains the exe, `runtime\`, the matching data tree, and
  (for upstream packaging) `steam_appid.txt` + `tools\`; app id is 4760/4700 per game.
- `SHA256SUMS` verifies for all artifacts; sizes are sane; Retail has `.xdb`.
- A Debug REX-only smoke build succeeds first; then a Release (or Retail) build of both games.
- Report toolset/SDK/vcpkg versions and the exact build commands in `result.json`/log.

### 9.6 Build results (2026-10-28)

| Run | Config/target | Artifact(s) | Size | SHA-256 |
|---|---|---|---|---|
| `debug-rex-20261028T140038Z` | Debug / REX | `REX-Debug.7z` | 123,995,979 B | `5d1af3d36a9c...6a4413cd` |
| `release-all-20261028T140558Z` | Release / both | `REX-Release.7z` | 123,729,904 B | `4bfc3a684e39...a3a5f23a2` |
| `release-all-20261028T140558Z` | Release / both | `M2EX-Release.7z` | 273,314,726 B | `c96e461d03ea...0bea5b55ba` |
| `20261029T105117Z-13cef6` | Retail / both | `REX-Retail.7z` | 129,630,973 B | `227f43a4...1987787` |
| `20261029T105117Z-13cef6` | Retail / both | `M2EX-Retail.7z` | 281,590,472 B | `98d18aa7...32213ed1` |

- `REX.exe` Debug 59.5 MiB, Release 38.1 MiB, Retail 38.1 MiB; `M2EX.exe` Release 52.3 MiB,
  Retail 52.3 MiB; all stamps include `7375dfe6`.
- Packages contain exe, runtime DLLs, matching data tree, `steam_appid.txt`, and modder `tools/`.
- Debug/Release have no `.xdb`; that is expected. The Retail package has `REX.xdb` and `M2EX.xdb`;
  signing is skipped because no certificate is configured.
- Host verification: `sha256sum -c SHA256SUMS.host`, `7z` integrity/listing, commit stamp, app-id,
  exact source-data membership, and `.xdb` presence.
- Latest published run is Retail; newest-only retention removed the older Release run.

---

## 10. Stage 4 - host orchestration and publishing (implemented)

`rex-build.sh` flags:

```
--source <path>            local clone, ZIP, or directory (required unless state is reused)
--config Release|Debug|Retail   default Release
--target all|rex|m2ex           aliases: romans|rtw, medieval2|m2
--format 7z|zip|both            default 7z (canonical upstream archives)
--pdb                          optional separate symbols archive
--force                        ignore up-to-date fingerprint
--prepare-only                 import + bundle + transfer, no build
--no-vm-start                  require an already-running VM
--stop                         power off the VM after the run
--dry-run                      print the plan
--timeout <seconds>            overall build timeout (default 7200)
```

Phases (under a host `flock`):

1. doctor/preflight; import source; compare fingerprint to `state.last_source_fingerprint` and
   skip if unchanged and artifacts verify.
2. ensure VM running; add runtime NAT rule; wait for key-only SSH.
3. choose seed vs delta from the guest HEAD; scp bundle + `request.json`; verify SHA.
4. run `apply-bundle.ps1`; verify HEAD and clean status.
5. run `build.ps1`; tee the log; on failure fetch `result.json`/log and fail.
6. fetch `REX.7z`/`M2EX.7z`, manifest, result, log; verify hashes, `7z t`, exe PE/commit,
   archive membership, data counts vs the source record.
7. publish atomically to `runs/<run_id>/`, update `latest`, `state.json`, `index.tsv`; retention
   keeps the newest run overall + the newest run of every branch + `keep.txt` pins, refreshes
   `branches/<branch>` links/projections, and prunes old guest outboxes.

Exit codes: `0` success/up-to-date, `2` usage, `3` preflight, `4` source import, `5` VM/SSH,
`6` bundle/apply, `7` build, `8` artifact verify, `9` publish, `75` lock busy.

### 10.1 Implementation status (2026-10-29)

- `pipeline/rex-build.sh` implements phases 1-7, host `flock`, `--dry-run`,
  `--prepare-only`, `--no-vm-start`, `--stop`, `--force`, `--timeout`, and
  seed/delta/none bundle selection.
- `pipeline/rex-status.sh` reports VM/SSH, lock, saved source/bundles, latest
  published run, packages, and free disk; supports `--json`/`--quiet`.
- `runs/<run_id>/`, `latest`, `state.json`, `index.tsv`, per-branch retention
  (newest overall + newest per branch), `branches/` links and `keep.txt` are implemented;
  the live runs exercised the publish path.
- Validated offline only: `bash -n`, `rex-build.sh --help`, `--dry-run` with saved
  state and with `--source`, `rex-status.sh` text/`--json` (including a disposable
  fake published run), and the up-to-date skip path (VM stayed poweroff throughout).
- **First live attempt (2026-10-29):** VM start, apply/skip, and the Release
  both-games build succeeded; verification failed on the 12-vs-8 character
  commit stamp. Fixed.
- **Second live attempt (2026-10-29):** both games built again; verification
  then failed because it counted only `data/` entries against the full data
  tree. Replaced with exact source-file membership verification.
- **Third live attempt:** build/packaging succeeded, but a transient SSH MAC
  error aborted outbox fetch. Added 3-attempt retries for scp transfers.
- **Fourth live attempt (success):** run `20261029T100228Z-be0f0d` built,
  verified, and published both Release packages; `latest`, `state.json`, and
  `index.tsv` updated; retention pruned older builds; VM powered off. Stage 4
  is complete.
- **Retail validation (success):** run `20261029T105117Z-13cef6` built and
  published both Retail packages with `REX.xdb`/`M2EX.xdb`; the first attempt
  exposed an `archive_has` SIGPIPE false-negative under `pipefail`, which was
  fixed and retested. Packages are unsigned because no signing certificate is
  configured. Newest-only retention removed the previous Release run.
- Limits: `--format both` is rejected; `7z` and `zip` are supported. `--pdb` is
  forwarded to `build.ps1` but 7z packaging does not include symbols. Retail
  `.xdb` acceptance awaits the first live Retail run.

---

## 11. Stage 5 - docs, convenience, regression tests (complete)

- Project README/PLAN/runbook: done; workspace and kit build guides synced.
- `pipeline/tests/linux-only.sh`: automated shell syntax, path-guard, source check-only,
  synthetic import/idempotence, Stage 4 dry-run/status, cleanup retention, source-data
  membership, menu/docs presence, state-JSON tests, and branch-label/per-branch-retention/
  migration tests. **44/44 pass**, entirely in a temporary sandbox; no VM is started.
- `rex-menu.sh`: interactive status, doctor, build (source/config/target/format), VM
  start/stop/SSH, cleanup, and latest-artifact view.
- `rex-status.sh`: VM/SSH, lock, source/bundles, latest run, package hashes/sizes, free disk;
  text and `--json`.
- `rex-cleanup.sh`: host Stage 4 retention and optional guest outbox pruning; keeps the
  newest run overall plus the newest run of every branch, with `keep.txt` pinning.
- Branch labels (`rex-import-source.sh`/`rex-build.sh --branch`) and the
  `pipeline/lib/runs.py` retention/branch-view module; status and menu show saved
  builds per branch.
- Desktop launcher `pipeline/rex-menu.sh` (interactive terminal menu).
- Docs sync: `build-guide/BUILD-GUIDE.md` in this repo and the kit copy now point at the
  automated pipeline and current stage status.

---

## 12. Interfaces and schemas

### 12.1 Import CLI (implemented)

| Command | Purpose |
|---|---|
| `rex-import-source.sh <source>` | Import a clone/ZIP/directory; write bundles + state |
| `rex-import-source.sh <source> --base <commit>` | Also create a thin delta from base |
| `rex-import-source.sh <source> --check-only [--json]` | Validate/fingerprint/targets only; no writes |
| `--ref <name>` | Clone ref override (default `2022`) |
| `--force-seed`, `--no-keep-tree`, `--json`, `--quiet`, `--help` | Options |

Exit codes: `0` ok, `2` usage, `3` environment, `4` source import/validation, `6` bundle
creation, `75` import lock busy.

Key output keys: `SOURCE_JSON`, `KIND`, `REF`, `COMMIT`, `COMMIT_SHORT`, `FINGERPRINT`, `FILES`,
`TARGETS=rex,m2ex`, `MAX_PATH`, `MODE`, `SEED_BUNDLE`, `SEED_SHA256`, `DELTA_BUNDLE`,
`DELTA_SHA256`.

### 12.2 Source state JSON (current)

```json
{
  "schema": 1,
  "created_utc": "2026-10-28T12:10:00Z",
  "generator": "rex-import-source.sh",
  "source": {
    "kind": "zip",
    "input_basename": "m2tw-2022.zip",
    "ref": "2022",
    "commit": "7375dfe6d77bd5bcf0e3b63e5011fa5477dee6e3",
    "commit_short": "7375dfe6d77b",
    "archive_sha256": "5b2a29a7...75a7bd",
    "fingerprint": "5253feed...644fef7",
    "file_count": 17771,
    "total_bytes": 2561736399,
    "winpath_guard": {"clean": true, "checked": 19293, "max_path_length": 150, "max_path": "..."},
    "import_index": 2,
    "import_repo": "$HOME/m2tw-build-tool/src/import-repo.git",
    "tree_dir": "$HOME/m2tw-build-tool/src/import-0002",
    "targets": {
      "rex":  {"game": "Rome: Total War (RTW)", "solution": "romans.sln",
               "project": "romans.vcxproj", "binary": "REX.exe",
               "build_target": "romans", "build_py_target": "rtw",
               "data_dir": "data_rtw", "data_files": 992, "data_bytes": 317307217,
               "package": "REX.7z", "appid": "4760"},
      "m2ex": {"game": "Medieval II: Total War (M2TW)", "solution": "medieval2.sln",
               "project": "medieval2.vcxproj", "binary": "M2EX.exe",
               "build_target": "medieval2", "build_py_target": "m2",
               "data_dir": "data_m2tw", "data_files": 1808, "data_bytes": 553451176,
               "package": "M2EX.7z", "appid": "4700"}
    },
    "runtime": {"dir": "runtime", "files": 49, "bytes": 31173165},
    "totals": {"data_files": 2800, "data_bytes": 870758393}
  },
  "bundles": {
    "ref": "refs/heads/2022",
    "mode": "delta",
    "delta_reason": null,
    "seed":  {"path": "...-seed.bundle", "size": 927610067, "sha256": "b73320..."},
    "delta": {"path": "...-delta-from-16df04b49366.bundle", "size": 91007428,
              "sha256": "2834cc...", "base_commit": "16df04b...", "base_short": "16df04b49366"}
  }
}
```

### 12.3 Future request/result/manifest schemas (Stage 3/4)

- `request.json`: `run_id`, `commit`, `config`, `target` (`all|rex|m2ex`), bundle name/SHA/mode,
  package format, `include_symbols`.
- `result.json`: `status`, `exit_code`, `config`, `targets` built, `packages` (name, size, sha256,
  format), `guest` (hostname, user, head, commit stamp), `toolchain` (MSVC/SDK/vcpkg versions),
  `error` (if any).
- `manifest.json` (host, published): schema, run id/timestamp, source block (as above), build
  block with `config`, `target`, per-game packages, toolchain, timings, guest block, status.
- Published run layout: `runs/<id>/REX-<config>.7z`, `M2EX-<config>.7z`, `manifest.json`,
  `SHA256SUMS`, `build.log`, `result.json`; `latest` symlink updated atomically.

---

## 13. Tests and verification

### 13.1 Stage 1 - completed

| Test | Pass criterion | Result |
|---|---|---|
| Syntax/help/compile | no errors; help exits 0 | pass |
| Guard: clean and malformed fixtures | clean tree 0; reserved/case/trailing/absolute/invalid -> violations (exit 1) | pass |
| Real legacy ZIP import | dual-game layout valid; guard clean; commit/fingerprint/seed produced | pass (17,365 files; seed 836,962,618 B) |
| Current ZIP import | dual-game layout valid; guard clean; seed + thin delta | pass (17,771 files; seed 927,610,067 B; delta 91,007,428 B) |
| Directory mode on unpacked source | fingerprint equals ZIP import fingerprint | pass (`5253feed...`) |
| Seed round-trip in `/tmp` | empty repo -> seed; HEAD matches; clean; `fsck` clean | pass |
| Delta round-trip in `/tmp` | base -> delta; HEAD matches; 657 files changed; clean; `fsck` clean | pass |
| Negative delta | applying without prerequisite base fails | pass |
| Clone mode (fixture) | real commit preserved; dirty-tree refusal | pass |
| Idempotent re-import | same commit, history stays 2, bundle hashes unchanged | pass |
| `--check-only` dir/ZIP | rc 0; no state/bundle/tree writes; no temp leftovers | pass |
| Doctor | host + VM-config PASS; expected Stage-2 WARNs only | pass (0 FAIL) |
| `share_audit` pipeline/state/logs | 0 findings | pass |
| VM side effects | none (poweroff before/after; no config change) | pass |

### 13.2 Stage 2 acceptance - complete

| Check | Result |
|---|---|
| Key-only SSH after cold headless start | pass (~11 s at the lock screen) |
| Identity/admin | `BUILDER\builder`, administrator rights confirmed |
| Interactive authentication refused | pass; server offers `publickey` only |
| Host-key fingerprint pinned | pass; ED25519 fingerprint matches report and known_hosts |
| Runtime NAT only, bootstrap ISO detached | pass; SATA port 1 `none`; only the non-persistent `rex-ssh` forward |
| Bootstrap/harden reports | pass; `ready` / `hardened` |
| Doctor `--vm` | pass=29 warn=2 fail=0 (warnings: Preview MSVC marker, 7-Zip) |

### 13.3 Stage 3 acceptance - Debug+Release complete

| Check | Pass criterion | Result |
|---|---|---|
| Apply/seed | guest HEAD == imported commit; worktree clean; no remotes | pass (HEAD `7375dfe6d77b`, clean, caches preserved) |
| Preflight | repo/commit/toolchain/packaging mode verified | pass (`stage3-preflight-debug-rex`) |
| Build | `git_version.h` contains the commit; requested solutions exit 0 | pass (Debug REX, Release both) |
| Executables | expected exes present and correctly sized | pass (REX Debug 59.5 MiB, REX Release 38.1 MiB, M2EX Release 52.3 MiB) |
| Packages | `7z` integrity; exe, runtime, data tree, `steam_appid.txt`, `tools/`; SHA256SUMS | pass for Debug REX and Release both |
| Provenance | exe contains short commit; manifest/hashes verify | pass (`development x64 7375dfe6`) |
| Dual game | REX appid 4760 / M2EX appid 4700; matching data dirs | pass |
| Retail | `.xdb` present | not run (optional) |
| VM safety | clean shutdown saved artifacts; clean builder spare clone | pass (~67 GiB clean builder, fresh 40 GiB build disk, no builds/artifacts, preflight OK) |

### 13.4 Reproducibility

Do not require byte-identical executables. Record commit, config, MSVC toolset, Windows SDK,
vcpkg triplet/versions, and packaging tool versions. Compare embedded commit, PE machine, and
package membership. PDB GUIDs/linker timestamps and signing status explain expected differences.
CI ships unsigned Retail tester packages; local Retail may differ if a signing cert is present.

---

## 14. Risks, edge cases, and mitigations

| Risk | Detection | Mitigation |
|---|---|---|
| Guest lacks Python 3 or 7-Zip | Stage 3 preflight | Install/repair before build; degraded native-zip fallback if unavoidable |
| `build.py` hard-codes `C:/Program Files/7-Zip/7z.exe` | preflight `Test-Path`, packaging failure | Install 7-Zip at the standard path; fallback packager |
| Missing modder tools / `.xdb` for REX package | `build.py` warnings; archive listing | Build `medieval2` first (or `all`); fail Retail packaging if `.xdb` missing |
| CI/local config drift (CI = Retail) | manifest/log records config | Keep default Release but record config; use Retail for ship/nightly parity |
| `build.py --build` deletes `obj/<sln>` | log/build duration | Pipeline builds with the kit script, then packages without `--build` |
| Dual-game data differences / shared-data warnings | `build.py check_shared_data` output | Warnings only; verify package membership per target |
| Source ZIP vs clone provenance | state `kind`/`archive_sha256` | Clone preferred for real commit; ZIP synthetic commit recorded |
| Re-import duplicate history/trees | state/commit reuse logs | Idempotent commit/bundle/tree reuse |
| Delta larger than 80% of seed | bundle size ratio | Force seed fallback |
| Dirty/odd clone | status/submodule/LFS/symlink checks | Refuse import with actionable error |
| Windows path constraints | path guard | Reject before transfer |
| SSH bootstrap missing | doctor guest SKIP | Stage 2 user-run bootstrap; no VM start by doctor |
| Cold-start authentication policy changes | boot probe | Re-verify before unattended runs; do not store recovery material |
| Guest disk exhaustion | preflight free-space checks | Retention, cleanup, fail early |
| Long build time / host sleep | run log/timeout | 40-90 min cold estimate; keep host awake; incremental builds |
| Package signing expectations | `build.py` thumbprint check | CI unsigned; local optional signing via upstream logic |
| Old artifacts baseline | `latest`/`legacy` untouched | New runs under `runs/`; legacy preserved |
| Windows Update stalls installing OpenSSH | bootstrap sits at the optional-feature step | Bundled checksum-verified OpenSSH package is installed first; ISO retains the in-box fallback |
| Preview MSVC toolset marker missing | `guest.toolset` doctor WARN; first build result | **Stable v145 14.52.37025 fallback explicitly selected**; if the first build shows toolset/vcpkg ABI errors, install Preview and/or rebuild vcpkg |
| 7-Zip was missing | `guest.7zip` doctor check | **Resolved:** 7-Zip 26.05 installed; native zip fallback still documented for offline cases |
| NuGet not on default PATH | `where nuget.exe` empty | Stage 3 prepends `F:\tools` and Git's cmd dir and calls `F:\tools\nuget.exe` |
| Transient VirtualBox session lock after GUI shutdown | `startvm` "already locked by a session" | `rex-vm.sh` retries start up to 15 times; cold-start test passed on retry |
| Guest drive-letter confusion (`D:` ISO vs `F:` build) | doctor volumes | Config uses `F:/m2tw`; bootstrap ISO is detached after Stage 2 |
| Kit-wrapper build flakiness (`lua.hpp`) | intermittent compile failure despite correct vcpkg path | **Resolved:** `build.ps1` calls MSBuild directly with `/nr:false` and explicit properties; kit script kept as fallback |
| Stable-toolset/vcpkg ABI mismatch | build/link failures | **Validated:** Debug + Release both built and linked with stable v145 14.52.37025 |
| Disk pressure from VM backups | host free space | One 112 GiB full clone + snapshots retained; ~100 GiB free, so no second full clone |

---

## 15. Rollout and rollback

Rollout checkpoints:

1. **Stage 1 (done):** pipeline scaffolding, dual-game import/guard/bundles, doctor, Linux tests.
2. **Stage 2 (done):** one-time bootstrap ISO; key-only SSH at lock screen after cold headless
   start; doctor `--vm` green.
3. **Stage 3 smoke (done):** apply current bundle; Debug REX-only build; verify commit stamp/exe/package.
4. **Stage 3 release (done):** Release build of both games; verify dual packages/data/runtime.
   original snapshots retained; clean builder clone rebuilt with a right-sized build disk; Retail remains optional.
5. **Stage 4 (done):** orchestrator + publish + newest-only retention; live Release/all run published.
6. **Stage 5 (done):** 30 Linux-only tests, interactive menu, cleanup command, runbook, share-kit
   builder, desktop launcher, docs sync.

Rollback:

- Host: stop/remove runtime NAT forward; detach bootstrap ISO; delete new `runs/`/`latest` symlink;
  remove SSH key/config entries if bootstrapping is abandoned; keep `incoming/`, `bundles/`,
  `state/` and legacy artifacts.
- Guest: stop/disable sshd; remove the firewall rule and installed key; remove `F:\m2tw-ci`;
  keep `F:\m2tw`, VS, and caches. A fresh checkout can be re-seeded from bundles.
- No GitHub account state, no host sudo changes, no stored Windows account data to revoke.

---

## 16. Open questions

1. **Default pipeline config:** `Release` (current default) vs `Retail` (upstream nightly parity).
   Recommendation: keep Release for playable builds, offer `--config Retail` for ship parity.
2. **Canonical artifact format:** `7z` (upstream) vs `zip` (host-convenience) vs both. Current plan:
   7z canonical, optional zip conversion on publish.
3. **Signing:** is a code-signing certificate available on the guest for Retail? CI ships unsigned.
4. **Guest repo path:** confirmed `F:\m2tw` (caches present); fresh `C:\dev\m2tw` remains an
   alternative if the tree ever needs a clean rebuild. Current plan: seed `F:\m2tw` in place.
5. **VM lifecycle:** VM is currently running headless. Keep running by default; `--stop` powers off.
6. **Debug symbols:** keep PDBs out of normal packages? Current plan: no; optional separate archive.
7. **Preview toolset + 7-Zip:** 7-Zip 26.05 is installed. The Preview MSVC marker is missing, but
   the stable v145 14.52.37025 fallback produced successful Debug and Release builds; installing
   Preview is now optional unless Retail requires it.
8. **Signing:** is a signing certificate available for Retail? CI ships unsigned; local Retail
   can remain unsigned unless the user supplies one.

---

## 17. Evidence and provenance

Facts verified by inspection/test (2026-10-28), relative to `src/import-0002/` unless absolute:

- `README.md` (build/deploy/release sections; M2TW/RTW dual product).
- `.github/workflows/build.yml` (nightly Retail tester workflow; `py build.py all`).
- `build.py`, `util/deploy_to_steam.py` (`GAMES` mapping, package layout/archive names/appids),
  `util/msbuild.py` (vswhere/MSBuild invocation).
- `romans.sln` / `romans.vcxproj` (`TargetName REX`), `medieval2.sln` / `medieval2.vcxproj`
  (`TargetName M2EX`), `defaults.props` (OutDir/IntDir, configs, vcpkg).
- `data_rtw/` and `data_m2tw/` trees (counts/sizes; the two games' data roots).
- `build-guide/BUILD-GUIDE.md` (host-side build recipe, in this repo) and kit copy at
  `$HOME/.local/share/m2tw-builds/legacy-build-kit/`.
- Stage 1 outputs: `state/source-*.json`, `bundles/*.bundle` + `.sha256`, `logs/import-*`,
  `src/import-repo.git` (`fsck` clean), retained trees `src/import-0001/`, `src/import-0002/`.
- Stage 3 outputs: `state/stage3.json`; `pipeline/guest/apply-bundle.ps1`,
  `pipeline/guest/build.ps1`, `pipeline/guest/check-syntax.ps1`; `logs/stage3-apply-seed.log`,
  `logs/stage3-preflight.log`, `logs/stage3-guest-inventory.json`, `logs/stage3-doctor.json`;
  `bootstrap/7-Zip.provenance.txt`; seeded guest repo HEAD `7375dfe6d77b`.
- Stage 3 build artifacts: `$HOME/.local/share/m2tw-builds/runs/<run-id>/<run-id>/`
  (`REX-Debug.7z`, `REX-Release.7z`, `M2EX-Release.7z`, manifests, results, SHA256SUMS, logs);
  `latest` symlink; executable stamps `development x64 7375dfe6`.
- VM safety: `state/vm-backups.json`; original snapshots `pre-stage3-build-20261028T133357Z` and
  `post-stage3-build-20261028T143613Z`; clean builder clone
  `windows11-clean-builder-20261029` (~67 GiB, powered off, 40 GiB build disk, clean-builder-base snapshot only).
- Fresh-Windows provisioner: `pipeline/guest/provision-and-build.ps1`,
  `pipeline/guest/INSTALL-AND-BUILD.cmd`, `pipeline/PROVISION-BUILD.md`,
  `pipeline/rex-provision-build.sh`; test logs `logs/stage3-provision-*.log`
  and `logs/stage3-host-wrapper-check.log`.
- Stage 4: `pipeline/rex-build.sh`, `pipeline/rex-status.sh`, `state/stage4.json`;
  live run `runs/20261029T100228Z-be0f0d/`; logs `logs/20261029T100228Z-be0f0d.log`,
  `logs/stage4-live-20261029T100228Z-console.log`, plus earlier dry-run/status logs.
- Stage 5: `pipeline/rex-menu.sh`, `pipeline/rex-cleanup.sh`,
  `pipeline/tests/linux-only.sh`, `pipeline/RUNBOOK.md`,
  `pipeline/rex-menu.sh`, `state/stage5.json`;
  test log `logs/stage5-linux-tests.log` (32 pass / 0 fail).
- Stage 2 outputs: `state/stage2.json`; `pipeline/make-bootstrap-iso.sh`; `pipeline/rex-vm.sh`;
  `pipeline/guest/{bootstrap-ssh.ps1,harden-ssh.ps1,RUN-BOOTSTRAP-AS-ADMIN.cmd}`;
  final ISO `$HOME/.local/share/m2tw-builds/vm-disks/rex-bootstrap.iso` (SHA-256 `771beff...`);
  public fallback `bootstrap/OpenSSH-Win64.zip` + provenance; guest evidence in
  `bootstrap/guest-reports/`; lock-screen screenshots in `logs/stage2-*.png`.
- Live guest checks: `rex-doctor.sh --vm` (host + guest) with key-only SSH as `builder`;
  guest inventory `F:\m2tw` (113,356 files, ~23.8 GB, caches present) and toolchain versions as
  recorded in `state/stage2.json`.
- VM facts: read-only `VBoxManage showvminfo windows11 --machinereadable`; prior planning-session
  boot probe (no BitLocker prompt, lock screen, no SSH service).
- Planning session: `session-cc7b9716-d59b-4dff-a66a-020ad5c34585` (v1 plan and user decisions).

Inference/estimates (not yet verified): cold build duration 40-90 min; package sizes roughly
0.4 GiB (REX) and 0.65 GiB (M2EX) uncompressed before compression; first vcpkg restore may need
network access; signing availability.

---

## 18. Next actions

1. **Clean-Windows provisioning:** run `provision-and-build.ps1` end-to-end on a genuinely clean
   Windows x64 machine/VM to prove the unattended Visual Studio install and first build.
2. **Optional polish:** decide whether to pin the Retail build in `keep.txt` before another full
   build, and refresh the tools share kit after any further changes.
3. Keep the clean builder clone/snapshots current; check host/guest disk before another full clone.

---

## 19. Tool versions v0.0001-v0.0011 (2026-11-08)

The launcher/front-end moved from v0.0001 to v0.0005 without changing build output
(version numbers are now 1/10000 steps: the former v5 is v0.0005, versions continue
v0.0006, v0.0007, ...):

- **v0.0002** - `.desktop` entries are `@HOME@` templates rendered by `launcher/install.sh`
  (no hard-coded builder home path; separate Build Manager shortcut); new
  `launcher/m2tw-deps.sh` reports missing host tools with `apt` download/installed
  size estimates and offers install; the launcher supports multiple branches
  (`M2TW_BRANCHES`), `RETENTION_PER_BRANCH`/`RETENTION_RUNS` exports and optional
  post-build installation.
- **v0.0003** - `pipeline/lib/runs.py` keeps `--keep-per-branch N`; new
  `pipeline/rex-install-build.sh` detects Steam/game directories read-only and
  installs published packages only into managed copies or explicitly chosen game
  directories (a Steam library is refused); `gui/` adds the PyQt5 M2TW Build
  Manager.
- **v0.0004** - `windows/` adds a Windows-only, no-VM WinForms manager that drives
  `pipeline/guest/provision-and-build.ps1`; the provisioner gained additive
  `-PrerequisitesOnly` and `-PreflightReportPath` switches.
- Share kits: `pipeline/make-share-kit.sh --flavor linux|windows|all` builds the
  Linux tool kit and the Windows-only kit (no source, builds, VM images or keys)
  under `dist/`.
- **v0.0005** - the installed GUI shortcut works through the `~/.local/bin` symlink
  (wrapper resolves its real path); disk-space budgeting added: launcher
  `--space-plan` + build-preflight refusal when theoretically short of space, GUI
  space panel and confirmation guards, installer target-space guard, Windows manager
  predicted-space planner; `pipeline/tests/full-stack-smoke.sh` covers the installed
  shortcut launches, space guards and all light suites.
- **v0.0006** - a real Windows 11 VM (PowerShell 5.1) run of the Windows-only manager
  exposed that its runner reported child exit codes as 0 (`Start-Process` without
  `-Wait`), which could mask failed builds; the runner now starts children through a
  small .NET/C# helper with correct exit codes and unchanged log streaming, with a
  regression test. Validated on the VM: manager self-test 9/9 and validation
  184/184; the space planner/prerequisite/report/game-detection paths ran against the
  real guest. No real build was started.
- **v0.0007** - documentation-only newcomer onboarding: `TLDR.md` (30-second quick start)
  and `START-HERE.md` (one-page package-aware reading order), included in the repository
  root and in both share kits.
- **v0.0008** - one-click Linux setup: `SETUP-AND-START.sh` at the share-kit/repository root
  runs the shortcut install, the dependency check/consent-install with disk-size estimates
  and offers to launch the Build Manager; tested with fake HOME/dependency fixtures.
- **v0.0009** - `SETUP-AND-START.sh` creates/repairs the double-clickable
  `M2TW Auto Builder Setup and Start - Shortcut.desktop` in the package folder (absolute Exec
  path + per-file trusted-launcher metadata, no file-manager preference changes), for file
  managers configured to display executable text files instead of running them.
- **v0.0010** - that shortcut is now portable and shipped inside the Linux package: it resolves
  its own folder at launch time (`GIO_LAUNCHED_DESKTOP_FILE`), so it works wherever the package
  is unpacked and after moving the folder; setup writes the same portable form.
- **v0.0011** - the one-click setup no longer closes its terminal while the Build Manager is
  still initialising (nohup+setsid detach, wait for the real GUI process, log to
  `~/.local/state/m2tw-build-manager/launch.log`, report failures instead of exiting silently).
- **v0.0012** - the Windows-only manager builds the newest commit of the `2022` branch by
  default (managed clone, fetched before every build; local clones are never updated), adds
  the optional Visual Studio 2026 profiles (minimal build-only default vs repository-README
  parity, existing installs modified only with consent) and optional GitHub Desktop.
- **v0.0013** - aligned with the upstream `docs/HOW_COMPILE.md`: five real build configurations
  end to end (Fast/Debug/Release/Bench/Retail; Fast/Bench packaged by the tool's native zip
  packager), stale-unity auto-recovery, vcpkg/NuGet dependency repair, `core.autocrlf=false`
  managed clones, docs/kits sync, and a real Windows-VM Release/all build of `52ef1850`.
- **v0.0014** - distribution and share-readiness release: `LICENSE.md` (free, non-commercial
  sharing; no selling/paid access; game rights with their owners; no warranty) surfaced in all
  user docs and both GUIs; the Linux share kit is portable (launcher resolves its own tool
  folder; kit staging rewrites host-only `ARTIFACTS_ROOT`/`VM_DISKS_DIR` defaults and drops the
  repo-only menu launcher); optional post-build install prompt (`M2TW_INSTALL_PROMPT`); build
  lock no longer inherited by daemon children; privacy audit of both kits clean (0 findings).
- **v0.0015** - tool version is explicit: root `VERSION` file (single source of truth) shown by
  the launcher banner/`--version` and in the Build Manager title/About/GitHub tab; GitHub sign-in
  made an explicit prerequisite (read-only `--check-github`, gh install via apt/pacman, SSH URL
  alternative); launcher fails fast with a writable-path message naming the setting.
- **v0.0016** - GUI-only GitHub sign-in: the Build Manager GitHub tab signs in with a personal
  access token (validated in-process, stored through `gh auth login --with-token`; optional
  browser device-code flow when packaged with `M2TW_GITHUB_CLIENT_ID`), launcher GUI-first login
  (`M2TW_GH_LOGIN=gui`, `--github-signin`), token never written or logged.
- **v0.0017 (2026-11-18)** - two onboarding features requested after v0.0016:
  1. **Linux VM setup wizard (new `launcher/m2tw-vm-setup.sh` + `launcher/VM-SETUP.md`)**:
     with the user's permission it checks whether a VM is installed, detects the installed VM
     managers (VirtualBox, VMware, KVM/QEMU with libvirt, GNOME Boxes), offers the recommended
     VirtualBox install through the dependency manager (`--only virtualbox`), and offers to
     create a Windows VM shell or guide the user through the manual route - stating all the
     requirements including the space (Windows 11 ISO ~6.5 GiB user-supplied, 80 GiB sparse VM
     disk/~60 GiB used, ~80-100 GiB free host disk, 8-12 GiB VM RAM, 4-8 vCPU, 20 GiB guest
     free, ~9 GiB download/~23 GiB installed guest toolchain, time estimates). It never downloads
     Windows, never installs Windows and never starts the VM. The launcher gained `--vm-check`
     (read-only report), `--vm-setup` (wizard) and a consent-based `M2TW_VM_SETUP=auto|1|0`
     build/dry-run preflight (warning-only: the pipeline still reports hard VM/SSH errors);
     `SETUP-AND-START.sh` has a VM step (`--no-vm`/`M2TW_SETUP_NO_VM=1` skips it).
  2. **Per-branch auto-install locations**: `M2TW_BRANCH_REX_DIRS` / `M2TW_BRANCH_M2EX_DIRS`
     map a branch to its own game folder (`branch=/absolute/game/folder;...`). A branch listed
     there is installed after every successful build of that branch even when
     `M2TW_INSTALL_AFTER_BUILD=0`, and its target wins over the global `M2TW_*_GAME_DIR`
     (copy-mode base copies, Steam refusal, prompt and warning-only failures preserved); the
     launcher reports the resolved targets in `--dry-run`. The **M2TW Build Manager** Games tab
     gained a "Per-branch install folders (auto-install)" table for the same keys (GUI 1.3).
  Tests: launcher 385 pass (312 baseline), new VM-setup suite 278 pass, GUI smoke 31 pass,
  pipeline linux-only and host full-stack smoke green; no real builds/VM starts/installs.
