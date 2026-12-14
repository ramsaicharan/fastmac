# Changelog

All notable changes are listed here. Versions follow [Semantic Versioning](https://semver.org).

## Unreleased — stale browser profiles from the popup

- **Stale browser test profiles can be cleared from the menu bar popup whenever there are
  any.** The card used to appear only past 1 GB or 20 profiles; now any idle profile over
  1 MB brings it up, alongside (not instead of) the two attention cards.
- **Deleted, not moved to the Trash.** These are throwaway profiles that test tools make
  again on their next run, and in the Trash they kept holding the space the button was
  meant to free. Each is still re-checked at the moment of deletion: only folders this user
  owns, directly inside a temp folder, recognisably a Chromium profile, with no live browser
  lock and untouched for 30 minutes. The confirmation says it cannot be undone.
- **Finds more of them.** Besides the user temp folder it now looks in `/private/tmp`
  (scripts using `mktemp -d` templates, such as `aaa-view-check.*`), and at Chrome's own
  hidden `.org.chromium.Chromium.*` and `.com.google.Chrome.*` folders. Other hidden folders
  are still ignored.

## Unreleased — clone-aware sizes

- **Space shared between clones is no longer counted as space a cleanup would free.** APFS
  clones (`cp -c`, Chrome's `code_sign_clone` copies under `/private/var/folders`, copied app
  bundles) share every block with the original, yet `st_blocks` and `du` count each copy in
  full: eight 1.43 GB Chrome clones looked like 11 GB and deleting them frees almost nothing.
  FastMac now asks APFS how many bytes a file owns alone (`ATTR_CMNEXT_PRIVATESIZE`) and:
  - **Cleanup sizes** (`Analysis.sizeOf`: storage watch findings, Quick Wins, Categories,
    orphaned app data, leftovers) report what deleting the folder frees, leaving out blocks
    shared with a file outside it. Installers in Downloads and VM & Disk Images use it too.
  - **The scan keeps allocated sizes**, so folder totals still add up to the bytes in use. The
    Inspector gains a **Shared with clones** line saying how much of a folder's size is shared,
    and `--bench` prints the same total.
  - **Installed app sizes, staging and undo checks, the duplicate finder and AI Storage still
    use allocated size**, because they describe the item itself or are compared byte for byte.
  - It is a lower bound: a folder that holds every copy of a clone set under-reports what
    deleting it frees, since each copy sees the others as sharing its blocks. Only files of
    4 MiB and up are asked (about 1% of files; a whole-home scan of 900,000 files stayed at
    about 6.5 s), so small clones keep their allocated size. Volumes that are not APFS fall
    back to allocated size.

## Unreleased — project leftovers and heavy swap

- **Project leftovers.** Storage watch's daily pass now also looks inside code projects for
  what tools leave behind run after run, and Categories lists it as **Project Leftovers**:
  - **Old test and audit runs** in `audit/`, `output/`, `outputs/`, `reports/`, `captures/`
    and `evidence/`, beyond the newest three per folder. A run the project's `.gitignore`
    covers is offered as safe; one git may track needs review.
  - **Frame captures behind finished videos**: `capture/` folders whose film already has a
    rendered file in `renders/`. The render itself is never a candidate.
  - **Agent working copies** that T3 Code, Codex and Claude Code keep per task, offered for
    review only, since a copy can hold work that was never pushed. Claude Code's live inside
    the project, in `.claude/worktrees/`; on one machine 64 of them held 10 GB.

  The popup shows a card from 1 GB and asks for attention from 5 GB; both open Categories,
  where each folder is reviewed before it moves to the Trash. The pass looks for git projects
  only in the usual code folders, a few levels deep, never enters a project or a dependency
  folder, measures only what it reports, and stops after 15 seconds (about 0.4 s across 96
  projects on the machine it was written for). It runs only while FastMac is open, like the
  rest of storage watch, and never sends a notification.

- **Heavy swap.** Mac Health now recommends inspecting memory when swap in use reaches half
  of installed RAM (and at least 2 GB), and marks it urgent at the full amount. A small Mac
  can page to disk constantly while macOS still reports normal pressure, so this is measured
  against RAM rather than inferred from pressure. It adds a recommendation only and leaves the
  overall health verdict to macOS pressure, storage and thermal state, as before.

## 2.1.0 — storage watch

- **Storage watch.** FastMac now watches *how fast* storage is filling and *where*, not just
  how much is free. The menu bar popup stays quiet until something needs attention, then
  shows at most two cards — each with its evidence, its size and a risk label:
  - **Filling fast** — a projection from the last three days of free-space readings, such as
    "less than 5 GB will be left within a day". Ordinary daily wobble raises nothing.
  - **Leftover browser test profiles** — headless-Chrome profiles that automated test runs
    left in the temp folder. One click moves the idle ones to the Trash. A profile a browser
    still holds, or one touched in the last 30 minutes, is never included.
  - **Caches that grew back** — Chrome, HyperFrames, npm, pip, Homebrew, Yarn and pnpm,
    Gradle and Xcode DerivedData, measured once a day. Clearing waits until the owning app
    is closed.
  - **Large apps unused for months**, and a **reminder to rescan** that names the folder that
    grew between your last two scans.

  It never scans your documents and never removes anything on its own. Readings are light:
  every 30 minutes, one free-space reading and a single listing of the temp folder (about
  80 ms); once a day, a fixed list of cache folders at background priority. It can be turned
  off in Settings → Storage watch. Optional notifications cover filling fast, leftover
  profiles and fast-growing caches, once per rise.

## 2.0.0 — first public release

FastMac is now open source under the MIT license.

- **Whole-Mac scanning.** Scan the entire startup disk, not just your home folder. The walk
  skips macOS's mirror of the data volume and every other mount, so each byte counts once.
- **Disk overview.** Every scan is shown against the whole disk: scanned, macOS volumes,
  couldn't read, and free, with purgeable space noted.
- **Guided Full Disk Access.** Before a whole-Mac scan, FastMac explains what it can't see,
  opens Privacy & Security → Full Disk Access, offers its icon to drag into the list, notices
  when access is granted and offers a rescan — including after "Quit & Reopen".
- **New look.** A shared design system (spacing, type, colour, motion) with a redesigned
  Mac Health dashboard and menu bar popup, including a frosted panel and animated readings.
- **Command-line tools** renamed to `fastmac` and `mactidy`, with state in `~/.fastmac/cli`.
- Fixed quick wins not being found when a scan starts at `/`.
