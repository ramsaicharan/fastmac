<div align="center">

# FastMac

**AI tools slowing your Mac down, or filling up its disk? See what's causing it, and fix it.**

A free, open-source menu bar app for macOS. It shows which project or app holds your memory and
storage, stops the servers you no longer need, and clears dead files after asking once.

[![CI](https://github.com/ramsaicharan/fastmac/actions/workflows/ci.yml/badge.svg)](https://github.com/ramsaicharan/fastmac/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/ramsaicharan/fastmac)](https://github.com/ramsaicharan/fastmac/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
[![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/overview-dark.png">
  <img alt="FastMac's overview: free space is low, 34 GiB can be cleaned, two idle servers hold 1.7 GiB" src="docs/screenshots/overview-light.png" width="820">
</picture>

</div>

## Made for Macs that run AI tools

Coding agents start servers, open test browsers and make copies of your project. Local models take
gigabytes each. Much of it stays behind when the work is done.

| What you notice | What FastMac shows | What you can do |
|---|---|---|
| **The Mac is slow** | The memory each project holds: its coding agents, its servers and all they started, including what macOS moved to disk | Stop the idle servers you choose. Unload a model from Ollama or LM Studio |
| **The disk fills up** | Test cache from removed worktrees, browser profiles left by test runs, caches nothing has changed in for two weeks | Delete them together, after one confirmation |
| **Space you can't explain** | Models from Ollama, LM Studio and Hugging Face. App caches of Claude, ChatGPT, Codex and Cursor. What your Claude and Codex chats take. Project copies left by Claude Code, Codex and T3 Code | Look at each one and decide. Chats are only measured |

Claude Code, Codex, OpenCode and Cursor's agent are named. Any other tool counts with the project it
runs in. You don't need AI tools to use FastMac: the rest works on any Mac.

## What it does

| | |
|---|---|
| **Clean** | One list, one button, one confirmation. It finds test cache for files that no longer exist, browser profiles left by test runs, replaced pictures in build caches, and caches nothing has changed in for two weeks. |
| **Memory by project** | What each project really holds, including what macOS compressed or moved to disk. Shows the servers nobody is connected to, and stops the ones you choose. |
| **Alerts that name the cause** | Tells you before the disk fills up, and what is filling it. |
| **Disk** | Scans the whole Mac and accounts for every byte. Browse folders, a map, the largest files, exact duplicates, and what grew since the last scan. |
| **Apps** | What each app and its data take, data whose app is gone, and everything that starts by itself. |
| **Tools** | Time Machine snapshots, small repairs, and what keeps the Mac awake. |
| **`fastmac` command** | The same rules for a terminal or a coding agent. |

Everything is free. No account, subscription, telemetry or third-party dependencies.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-bar-dark.png">
    <img alt="FastMac's menu bar popup" src="docs/screenshots/menu-bar-light.png" width="380">
  </picture>
</p>

## Install

### Download

The download needs macOS 14 or later and an Apple silicon Mac (M1 or newer).

1. Download `FastMac-<version>.zip` from the [latest release](https://github.com/ramsaicharan/fastmac/releases/latest).
2. Unzip it and drag **FastMac.app** into **Applications**.
3. Open it. FastMac isn't notarized by Apple yet, so the first launch is blocked with
   *"Apple could not verify FastMac"*. Click **Done**, then open
   **System Settings → Privacy & Security**, scroll to Security and click **Open Anyway**.
   You only need to do this once per version.
4. FastMac appears in the menu bar. Click it.

Each release lists the zip's SHA-256 checksum so you can confirm the download with
`shasum -a 256 FastMac-<version>.zip`.

### Build from source

Requires macOS 14 or later and Xcode 16 (or a Swift 6 toolchain).

```bash
git clone https://github.com/ramsaicharan/fastmac.git
cd fastmac
scripts/bundle.sh
open build/FastMac.app
```

`scripts/bundle.sh` builds a release binary, draws the app icon, writes the bundle and signs it
ad hoc. Copy `build/FastMac.app` to `/Applications` to keep it. To sign with your own
certificate, set `FASTMAC_SIGNING_IDENTITY`; see the [app guide](docs/app-guide.md#signing).

## Permissions

FastMac works without any of these.

| Permission | What it unlocks | When it's requested |
|---|---|---|
| **Notifications** | Alerts before the disk fills up | When FastMac first starts |
| **Desktop, Documents, Downloads** | Finding old test files in your projects, and measuring those folders | By macOS, the first time FastMac looks there |
| **Full Disk Access** | Measuring Mail, Messages, Safari and app containers in a scan, and listing the Trash | Before your first whole-Mac scan. FastMac opens the right page in System Settings |
| **Accessibility** | *Check responses*, which asks open apps whether they respond | Only when you use that check |
| **Administrator password** | Repairs that change macOS itself, such as rebuilding Spotlight | Each time you run one, through the standard macOS prompt |

## How cleaning stays safe

```mermaid
flowchart LR
    A[Look] --> B[List<br/>only what a rule recognises]
    B --> C[You confirm once]
    C --> D{Checked again<br/>same file, not in use}
    D -->|yes| E[Deleted for good,<br/>in the background]
    D -->|no| F[Stays, with the reason]
```

- **Clean accepts, it does not guess.** A file is listed only when a rule can say why nothing
  needs it: the source it was compiled from is gone, a newer version sits next to it, or it is one
  of a fixed set of caches that a tool fills again. A cache in use is never touched.
- **Everything else is your call.** Phone backups, old project runs, installers and large files are
  shown under **Worth checking**, with nothing chosen for you. For those you pick between
  **Delete** and **Move to Trash**.
- **Some things FastMac refuses.** Keys and saved passwords, mail, messages, photo libraries, cloud
  folders, git projects, chat history of coding agents, and macOS itself.
- **Nothing is deleted unattended** unless you turn that on in Settings, and then only dead files,
  never caches.
- **Servers are asked to quit,** never forced, and only after checking that nobody has connected
  since.
- Every deletion is written to `~/.fastmac/cleanup.log`.

## How it works

- **Scanning** reads sizes only, on all cores, with the macOS call that returns a whole folder at once
  (`getattrlistbulk`). A home folder with 930,000 files takes about 10 seconds on an 8 GB Mac.
  Symbolic links are never followed.
- **Whole-disk accounting.** macOS shows your data twice: under `/Users`, `/Applications` and
  friends, and again under `/System/Volumes/Data`. FastMac walks it once and fills in the rest from
  the system: macOS's own volumes, space it couldn't read, and free space.

  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/disk-overview-dark.png">
    <img alt="FastMac's disk bar, which always adds up to the whole disk" src="docs/screenshots/disk-overview-light.png" width="820">
  </picture>

- **Memory** is the footprint Activity Monitor calls "Memory", not the resident size other tools
  show. A preview server nobody opened since yesterday can show 5 MB there and still hold 900 MB
  in compressed memory and swap.
- **Self-checks.** The app carries its own headless checks (`--checkall`, `--navigation-check`,
  render checks and more), run on every pull request.

More detail, including limits, is in the [app guide](docs/app-guide.md).

## Command line

```
fastmac status      what fills this Mac: free space, swap, memory by project
fastmac clean       list files that can go; add --yes to delete them
fastmac servers     list servers in your projects; add --stop 5173 to stop the one on that port
```

It is the app itself under another name, so it follows the same rules. [`cli/`](cli/README.md)
shows how to link it, and a note to give your coding agent.

## Privacy

FastMac runs entirely on your Mac. It makes no internet connections. Its only network
requests go to `127.0.0.1`, to list loaded models if you run Ollama or LM Studio, and it
refuses redirects anywhere else. Activity history stays in
`~/Library/Application Support/FastMac` and can be turned off in Settings.

## FAQ

**I pressed Delete. Can I get it back?**
No. That is why Clean lists only files that can be made again or that nothing can use. For things
you pick yourself, choose **Move to Trash** if you are not sure.

**I moved things to the Trash. Why didn't free space change?**
The space is released when you empty the Trash. **Delete** frees it right away.

**Why does the disk bar show "Couldn't read"?**
Some space is invisible to ordinary apps: folders protected by macOS privacy controls, admin-only
system data, the Spotlight index, document versions and local snapshots. Allowing Full Disk
Access shrinks it; the rest needs administrator rights to measure.

**Will it make my Mac faster?**
It shows you what is actually using memory and storage so you can act on it. Stopping a server
that holds a gigabyte helps when memory spills onto the disk; freeing storage helps most when
the disk is nearly full. FastMac won't promise more than the measurements support.

**Why isn't it on the App Store?**
Measuring the whole disk and managing startup items need access the App Store sandbox doesn't
allow.

## Contributing

Contributions are welcome: bug reports, ideas and pull requests. Read
[CONTRIBUTING.md](CONTRIBUTING.md) for how to build, run the checks and open a pull request.
Please report security issues privately as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) © 2026 Ram Sai Charan
