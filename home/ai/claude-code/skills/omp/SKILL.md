---
name: omp
description: Run a one-off job in omp (Oh My Pi), the user's other coding agent, with `omp -p`. Use when the user asks for omp, or wants a prompt answered by a model only omp reaches, such as a local Lemonade model.
---

# omp

`omp -p` runs one prompt in a separate agent and prints its answer. It starts with no context from this conversation.

```bash
omp -p --no-session --model @slow --no-tools --tools=read,grep,glob "<self-contained prompt>" </dev/null
```

- Keep `--no-tools --tools=read,grep,glob`: it makes the run read-only. Without it omp edits files and runs commands with no approval prompt, so drop it only when the user asks for omp to do the work itself.
- Run it from the repository root and name paths instead of pasting contents.
- Piped text is added to the prompt: `git diff | omp -p … "Review this diff"`. With nothing to pipe, keep `</dev/null`.
- Models: `@smol` for quick questions, `@slow` for reviews and hard ones, or any id from `omp models`.
- Claude models in omp use the same plan quota as this session. For an independent non-Claude opinion use the `agy` skill.
- Long jobs: add `--max-time=10m` and give the command a matching timeout.

Check the answer against the code before acting on it.
