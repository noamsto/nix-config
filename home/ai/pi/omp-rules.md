# Worktree first

- Never edit or commit new work on a repo's default branch. Isolate it first
  with `wt switch -c <branch>`; each repo needs its own worktree.
- Subagents: work in the worktree your task names and never create another one.
  If the task would have you edit on the default branch, stop and report it.
