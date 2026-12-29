---
name: tern
description: Drive the Tern terminal you run in with the `tern` CLI. Use when $TERN_PANE is set and $TMUX is not, to run a server, watcher or long command beside you, show the user a file or web page, or read what another block shows.
---

# Tern

Your own block is `$TERN_PANE`. With `$TMUX` set you are in tmux inside Tern: use tmux for panes there.

## Blocks you own

You own the blocks you opened in this session. Type into, move, rename and close those. Every other block is the user's or another agent's, often mid-task: `tern ls` and `tern capture` are yours to use on them, anything more needs the user to ask for it.

Address blocks by id. Titles repeat, and `@focused` is wherever the user happens to be looking.

## Run something beside you

```sh
tern split "$TERN_PANE" right --json --keep-open -- sh -c 'just test'   # prints .block
tern wait BLOCK --until exit --timeout 600    # exits with the program's status, 124 on timeout
tern capture BLOCK --scrollback
tern close BLOCK
```

- Keep `--keep-open`: without it a block that succeeds closes and takes its output along.
- Quick commands belong in your own shell. Open a block for what the user will want to watch or what outlives the call.
- Close your blocks when done, except a server or view the user is still using.

## Show the user something

- File: `tern open PATH:LINE`, or `--preview` to leave the keyboard focus where it is.
- Web page: `tern browser '{"op":"open","owner":BLOCK,"url":"…","how":"beside"}'`.

## Everything else

`tern COMMAND --help` for arguments, `tern docs search WORDS` for the manual. On a remote host, run `tern` there over ssh: it drives that host's sessions.
