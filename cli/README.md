# Command line

## fastmac

The app's own rules, for a terminal or a coding agent. The command is the app itself, so there is
nothing to install and nothing that can drift apart. Link it into a folder on your `PATH` once:

```bash
sudo ln -s /Applications/FastMac.app/Contents/MacOS/FastMac /usr/local/bin/fastmac
```

```
fastmac status                 what fills this Mac: free space, swap, memory by project
fastmac clean                  list files that can go, deleting nothing
fastmac clean --yes            delete what the list marks [x], for good (not to the Trash)
fastmac clean --only npm,tests [--yes]    only these, by the names in the list
fastmac servers                list servers in your projects, stopping nothing
fastmac servers --stop 5173,4173          stop the servers on these ports, unless one is in use
fastmac login on               open FastMac when you log in; "off" ends that
```

Add `--json` to any of them for output a program can read.

- Without `--yes` or `--stop` nothing is deleted or stopped, and the last line shows the command that would act.
- With them, every item is looked at again first. Whatever is in use by then is left alone.
- A word the command does not know stops it, so a mistyped `--only` cannot clean everything.
- `fastmac login` is the switch in Settings. By itself it says how that stands.
- Exit code 0 means it ran, 1 that macOS refused, 64 that it did not understand you and did nothing.

### For coding agents

Put this in the file your agent reads, such as `CLAUDE.md` or `AGENTS.md`:

```
When this Mac is low on space or memory, run `fastmac status --json`, then `fastmac clean` and
`fastmac servers`. Show me what they list and wait for my yes before adding `--yes` or `--stop` with
ports. A server may belong to another session.
Never delete caches by hand.
```

## mactidy

An older Bash script with its own list of caches and stale build folders. It shows what it would do,
and `--apply` moves things to the Trash. It never deletes. Run `cli/mactidy help`.
