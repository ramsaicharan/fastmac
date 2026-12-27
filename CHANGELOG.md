# Changelog

All notable changes are listed here. Versions follow [Semantic Versioning](https://semver.org).

## 3.0.0 — one-click Clean

FastMac now shows what your coding agents, their servers and your projects hold, and clears what they
leave behind. It works just as well on a Mac without them.

**Before you update:** Clean deletes for good, not to the Trash. For things you pick yourself you
can still choose **Move to Trash**.

### New

- **One-click Clean.** One list, one button, one confirmation, and the work goes on in the background
  while you do something else. It lists only what a rule recognises:
  - Vitest cache for files that no longer exist, mostly from removed worktrees;
  - pictures in a project's build cache that were drawn again since;
  - browser profiles left by test runs. One that nothing ties to a test is never ticked;
  - 19 caches that tools fill again, ticked once nothing in them has changed for 14 days;
  - the Trash, never ticked for you.

  Every item is looked at again right before it goes. What is in use stays, with the reason.
- **Memory by project.** What each project really holds, including what macOS compressed or moved to
  disk, with its coding agents and servers added up.
- **Idle servers.** Development servers nobody is connected to, and a button that asks the ones you
  choose to quit. One is ticked for you only after an hour in which it and all it started did nothing.
- **`fastmac status`, `clean` and `servers`** for a terminal or a coding agent, with `--json`. It is the
  app itself, so it follows the same rules. Nothing is deleted or stopped without `--yes`, or `--stop` and
  a port. `fastmac login on` opens the app at login.
- **Delete dead files every day without asking,** if you turn it on in Settings. Never caches.

### Changed

- **Six places instead of 26 screens:** Overview, Clean, Memory, Disk, Apps and Tools, with tabs. Mac
  Health, Insights, Resources and Advanced Tools became parts of these. The sunburst, flame, bubbles, mind
  map and age views are gone, and so are Quick Wins and the agent session watcher.
- **Delete instead of a queue.** Nothing is staged any more. You pick, you confirm once, and choose
  **Delete** or **Move to Trash**. An app and its data go to the Trash only, because data is matched by name.
- **Alerts name the cause,** and there are fewer: when memory spills onto a nearly full disk, when the disk
  is nearly full or soon will be, and when there is a lot to clean. Alerts about busy or growing apps are
  gone. They are now on by default, and macOS asks for permission at the first start.
- **Scans are faster,** by about a third on a home folder of 930,000 files. FastMac now reads a whole
  folder with one call.
- **Sizes leave out space shared between clones.** APFS copies share blocks with their original, so
  deleting one can free almost nothing. Clean-up sizes now say what really comes back, for files of 4 MiB
  and more. Scans still count what is allocated, so totals add up to the disk.
- **Swap has its own reading** on the overview.
- **Memory in use leaves out cached files,** which macOS drops when something needs the room, and counts
  what macOS sets aside at startup. The number is usually lower than before, and charts show a step at the
  update.

### Safer

- FastMac refuses to delete keys, sign-ins and saved passwords, mail, messages, photo and music
  libraries, iCloud Drive and other synced folders, and git projects.
- **Delete every extra copy** leaves alone the copies inside apps, libraries, dependency folders and
  `~/Library`, where each one is needed. Of the rest one always stays, and so does every copy inside a
  project until you tick it.
- iPhone and iPad backups are never listed as data of a removed app, and neither is data of an app that is
  still installed, or that changed in the last 60 days. A zip in Downloads is never called an installer.
- What may be the only copy can only go to the Trash: data apps keep in `~/Library`, settings in hidden
  folders, other disks, iCloud Drive, and folders that hold a project's history, keys, mail, a photo or
  music library, or something FastMac cannot see into.
- An extra copy is compared with the one that stays once more, right before it goes.
- Whether something is in use is asked again before each folder goes. If there was no time to look at every
  program, it stays.
- Files locked in Finder are never touched, and what would not go is said and not counted as freed.
- A project copy left by a coding agent, or an old test run, is only ever offered for you to judge.
- Safari is no longer offered for removal. It is part of macOS, so only its data would have gone.

### Removed

- The Python command-line tool and its report server. Its delete rules had drifted from the app's.
  `cli/mactidy` stays.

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
