# FastMac app guide

What each part does, how it decides, and where its limits are. Start with the
[README](../README.md) for installation and an overview.

FastMac lives in the menu bar. The window has six places in its sidebar, some with tabs at the top.

| Place | Tabs |
|---|---|
| [Overview](#overview) | Now, Over time |
| [Clean](#clean) | Clean up, AI models |
| [Memory](#memory) | By project, Processes |
| [Disk](#disk) | Folders, Map, Largest, Duplicates, Past scans |
| [Apps](#apps) | Installed, Startup |
| [Tools](#tools) | Maintenance, System |

## Menu bar

Click the icon for the popup: memory, CPU and free space, then only what is worth doing. There is a
**Clean…** card when files can go, a **Stop…** card when idle servers hold at least 256 MiB, and at
most one warning. Below that is what is running, by memory or CPU.

- Point at an app for **Quit** and **Force Quit**. Both ask first, and both check that the process is
  still the one you confirmed (its owner, number, start time and program).
- The stethoscope asks open apps for a reply, to find one that is stuck. It needs Accessibility
  access, asks at most 32 apps within eight seconds, and never reads windows or documents. No reply
  is a hint, not proof that an app is frozen.
- Right-click the icon for the six places, **Pause Monitoring**, **Settings…** and **Quit FastMac**.

Closing the window keeps FastMac in the menu bar. **Quit FastMac** stops it.

| Shortcut | |
|---|---|
| ⌘0 | Open the window |
| ⇧⌘0 | Open the popup |
| ⌘K, or ⌥⌘K from any app | Search pages, apps and servers |
| ⌘R, ⇧⌘R | Scan the home folder, or the whole Mac |
| ⌘, | Settings |

## Overview

**Now** gives one sentence about this Mac and one next step, then memory pressure, swap, storage and
heat. Pressure and heat are macOS's own readings. Swap matters most on a small Mac: it is memory that
did not fit, and it lives on the same disk that is running full.

**Over time** charts up to 30 days of readings kept every minute, and ranks the apps that used the
most. You can save a moment with a note, and export a range as CSV or JSON. Long ranges are thinned to
1,500 points, and exports hold those points. App names are left out of an export unless you add them.

## Clean

### Safe to delete

FastMac lists a file here only when a rule can say why nothing needs it.

| What | How FastMac knows |
|---|---|
| **Old test cache** (Vitest) | The cached file names the source it was made from, and that source no longer exists |
| **Replaced pictures** in a project's `node_modules/.cache` | The same picture was drawn again later and lies next to it. The old one is over a day old, and at least 20 pictures in that folder were replaced this way |
| **Browser profiles left by tests** | A Chromium profile in your temporary folders that no program has open, untouched for 30 minutes and never used again a day after it was made. Its name is one a test tool gives, or one of three or more that differ only in a random ending, such as `run-x7Kq2P` |
| **Browser profiles that may be yours** | Just as idle, but nothing shows that a test left it, as with a single `chrome-debug`. It may hold sign-ins, so it is never ticked for you |
| **Caches** | One of a fixed set: Chrome, Edge, Brave, Firefox, npm, Yarn, pnpm, Bun, pip, Poetry, Homebrew, CocoaPods, Cargo, Go, Gradle, Xcode, Simulator, HyperFrames |
| **Trash** | What you already threw away. Listed only with Full Disk Access |

A cache is ticked when nothing in it has changed for 14 days. Reading leaves no trace, so one that is only
read looks unused too; its tool then fills it again. Xcode device support and the Trash are never ticked
for you. You can tick or untick anything. A cache is blocked while its app is open, while a program has a
file in it open, or for five minutes after it changed.

**Delete** asks once. Then every item is looked at again: it must be the same file in the same place and
still unused. What passes is moved out of its place in one step and emptied in the background, so nothing
is ever left half-deleted. If FastMac quits before it is done, it finishes at the next start.
**This can't be undone.** Something that would not go, such as a file locked in Finder, is named and not
counted.

If Time Machine keeps snapshots on this disk, macOS holds on to deleted files for up to a day, so free
space can rise later. **Tools** shows those snapshots.

FastMac looks once a day, or every six hours when space is short. It looks for projects in Documents,
Developer, Projects, Code, src, repos, GitHub and Sites, a few folders deep.

**Daily, without asking.** Settings has a switch, off by default, that deletes dead files every day: old
test cache, replaced pictures and browser profiles left by tests. Never caches, never the Trash.

### Worth checking

Large things only you can judge: iPhone and iPad backups, old test runs and captures in projects, full
project copies left by coding agents, projects you stopped working on, installers in Downloads, developer
data and virtual machine disks. Nothing is chosen for you. Open a row to see each folder.

A project copy can hold work that was never pushed, and a backup may be the only copy of what was on a
phone, so look before you delete.

### AI models

What Ollama, LM Studio, Hugging Face, Claude, ChatGPT, Codex and Cursor keep on this Mac, in their
standard folders. A scan stops after 30 seconds or 150,000 entries and says so.

- **Models** can be deleted here, except Ollama's: they share files, so remove those in Ollama.
- **App caches** are built again. Quit the app first.
- **Chats** are only measured. FastMac never opens or deletes them.

**Loaded now** asks Ollama (`127.0.0.1:11434`) and LM Studio (`127.0.0.1:1234`) which models are in
memory, and can unload one. If your LM Studio needs a token, FastMac asks for it and forgets it when you leave the page.

## Memory

The bar splits this Mac's memory into **Apps**, **macOS**, **Compressed**, which macOS squeezed to make
room, and **Available**: free, or holding copies of files that macOS drops when something needs the room.

**By project** adds up what each project holds: coding agents, servers and everything they started. A
worktree counts to the project it was made from.

It uses the footprint, the number Activity Monitor calls "Memory". That includes memory macOS compressed
or moved to swap, which the usual resident size leaves out. Shared memory means totals are close
estimates, and stopping something does not always free exactly the number shown.

**Idle servers** wait for connections in one of your projects while nobody is connected. A server and
everything it started are one entry, listed after an hour of running, or at once when its folder was
deleted. FastMac looks for visitors every ten seconds, and a visit counts for ten minutes.

A server is ticked only after FastMac has watched all of it for an hour: no visitor, nothing started or
ended, hardly any processor time. One that uses the network by itself, as a tunnel or a bot does, is never
ticked for you. A visit that starts and ends between two looks goes unseen, which is why the list says
"nobody seen" and why nothing stops without your click.

Stopping asks the server, and then what it started, to quit. It never forces them, it leaves coding agents
and apps alone, and a server that has a visitor by then keeps running.

**Processes** shows processor use right now, the apps using the most, and the busiest processes with what
each one is. Its memory column is what sits in RAM this second, so it is lower than under By project. CPU
counts 100% per fully used core, so a busy app can go over 100%.

## Disk

**Scan whole Mac** or **Home folder only**. A scan reads sizes, never contents. It follows no links and
skips other disks. The bar at the top always adds up to the whole disk: what was scanned, macOS's own
volumes, what could not be read, and what is free.

- **Folders, Map, Largest.** Browse by size. Largest lists files over 50 MB.
- **Duplicates.** Compares contents, never just names. Ticked copies are extra, and one always stays: the
  one you filed in a folder rather than the one on the Desktop or in Downloads. Copies inside a project all
  stay until you tick them. Copies inside apps, libraries, dependency folders and `~/Library` are left out,
  because each one is needed where it is. So are copies made in Finder that still share their space:
  deleting one frees nothing. Both files are compared once more before one goes.
- **Past scans.** The last 200 scans, and what grew between two of them.

Select something and press **Delete…** to choose between **Delete** (right away, can't be undone) and
**Move to Trash**.

Some things can only go to the Trash, because they may be the only copy of something nobody can make again:

- what lies outside your home folder, on another disk or in iCloud Drive;
- data apps keep in `~/Library`, and hidden folders in your home folder. Caches, logs and downloads there
  can be deleted;
- a folder that holds a project's history, keys or sign-ins, mail, a photo, music or video library,
  something locked, or something FastMac cannot see into.

FastMac goes by places and names and never opens the files. The question names what is in the way.

**Copies that share blocks.** An APFS clone uses the same blocks as its original, so deleting it frees
almost nothing. Scans count what is allocated, so folder totals add up. What a clean-up promises to free
leaves shared blocks out, for files of 4 MiB and more.

### What FastMac refuses to delete

Your home folder and its main folders as a whole; keys, sign-ins and saved passwords; mail, messages,
contacts, calendars and notes; photo, music and video libraries; iCloud Drive and other synced folders;
git projects and their history; chat history of Claude and Codex; anything inside an app or library; and
macOS itself. What is inside your own folders can go when you pick it.

## Apps

**Installed** shows each app with the data that belongs to it, and when you last opened it. Apps that are
part of macOS, such as Safari, are left out. An app and its data go to the Trash, never straight away,
because the data is matched by name. **Data without an app** lists folders over 100 MB that match no
installed app by name, ID or maker and have not changed for 60 days. A command-line tool may still use
one, so look first. They go to the Trash too.

**Startup** lists what starts by itself. You can turn an item off and on again. System-wide items need your
Mac password; those files are renamed, not deleted. FastMac remembers what was there and tells you what
is new or changed.

## Tools

**Maintenance** shows Time Machine snapshots on this disk and a few repairs: the Open With menu, previews
and fonts. Repairs under **With your Mac password** show the exact command first, and macOS asks for the
password in its own window. FastMac never sees it.

**System** shows network speed, graphics load, battery, what keeps this Mac awake, and Docker containers.
Docker is read through its local socket only, and nothing there can be stopped or deleted.

## Alerts

On by default; macOS asks for permission when FastMac first starts. There are three:

- **Memory is spilling onto the disk.** Swap grew by 2 GiB within ten minutes while under 10 GiB is free.
  At most once an hour.
- **Nearly full.** Under 5 GiB is free. At most every six hours, and only after free space had recovered
  to 7 GiB.
- **Storage.** The disk will be nearly full soon at the current rate, or there is a lot to clean. At most
  every 12 hours.

Each alert names what is behind it and opens the page where you can act. An alert never stops or deletes
anything.

## Command line

`fastmac status`, `clean` and `servers` follow the same rules as the app. A command cannot have watched a
server for an hour, so it never chooses one: `--stop` needs the ports. `fastmac login on` opens the app at
login, like the switch in Settings. See [`cli/`](../cli/README.md).

## What FastMac keeps on this Mac

| Where | What |
|---|---|
| `~/.fastmac/cleanup.log` | What was deleted, moved, stopped or repaired. Old lines are dropped above 256 KB |
| `~/.fastmac/history/` | Up to 200 scan summaries: folder names and sizes |
| `~/.fastmac/storage-watch.json` | Free-space readings of the last 14 days, and the last look for files to clean |
| `~/.fastmac/test-sources.txt` | An index of which test cache came from which file, so the next look is quick |
| `~/.fastmac/deleting/` | Exists only while something is being deleted |
| `~/Library/Application Support/FastMac/Activity/` | Readings for **Over time**, 100 MB at most, for 1, 7 or 30 days |
| `~/Library/Application Support/FastMac/startup-baseline.json` | Startup items you have already seen |

Activity readings hold app names and paths. They never hold command arguments, environment variables or
project folders. Turn them off in Settings, or clear them under **Overview → Over time**.

## Full Disk Access

Optional. Without it macOS hides some folders, such as Mail and the Trash, and sizes come out too low.
macOS offers no way to ask whether an app has it, so FastMac's answer in Settings is a good guess.

## Signing

`scripts/bundle.sh` signs ad hoc by default. To use your own certificate, give its exact name or SHA-1:

```bash
security find-identity -v -p codesigning
FASTMAC_SIGNING_IDENTITY='Developer ID Application: Your Name (TEAMID)' scripts/bundle.sh
```

If that identity is missing or ambiguous, the script stops before building. It never falls back to ad-hoc
signing on its own, creates no certificate and changes no trust setting. For notarization, see
[releasing](releasing.md).

macOS ties privacy choices to an app's signature. An ad-hoc signature belongs to one build, so after
replacing the app macOS may ask for permissions again. See
[Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/).

## Checks

```bash
BIN="$(swift build -c release --show-bin-path)/FastMac"
"$BIN" --checkall
"$BIN" --navigation-check
"$BIN" --render-check /tmp/fastmac-pages
```

Every flag is in [`main.swift`](../Sources/FastMac/main.swift). Checks work on folders and servers they
create themselves and change nothing of yours. `--e2e` moves its own test folder to the Trash.

`--diagnose-apps 60` prints one minute of memory and CPU readings for AI apps as JSON. It reads nothing
else and records nothing.

## Not included

Network use per app, fan control, temperatures beyond what macOS and the battery report, browser tabs, and
stopping Docker containers.
