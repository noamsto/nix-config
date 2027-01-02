---
name: agy
description: Ask Gemini for a second opinion by running Google's Antigravity CLI (`agy -p`). Use when the user asks for Gemini, agy or Antigravity, or wants an independent non-Claude review of a diff, plan or design.
---

# agy

`agy -p` runs Google's own agent once and prints its answer. It starts with no context from this conversation.

```bash
agy -p "<self-contained prompt>" --model gemini-4-neon-high \
  --settings '{"permissions":{"deny":["write_file(*)","command(*)"]}}' </dev/null
```

- Keep the `--settings` deny rules: they make the run read-only. Drop them only when the user asks for Gemini to edit files or run commands. Never pass `--dangerously-skip-permissions`.
- Run it from the repository root. It can read files there by itself, so name paths instead of pasting contents.
- Piped stdin is ignored. It also cannot run `git`, so save a diff to a file and grant its directory:

  ```bash
  d=$(mktemp -d) && git diff > "$d/change.diff"
  agy -p "Review $d/change.diff. Report only real bugs, with file and line." --add-dir "$d" --model gemini-4-neon-high \
    --settings '{"permissions":{"deny":["write_file(*)","command(*)"]}}' </dev/null
  rm -r "$d"
  ```

- Models: `gemini-4-neon-high` for reviews and hard questions, `gemini-4-carbon-low` for quick ones. `agy models` lists the rest.
- Reviews can take minutes: give the command a 10 minute timeout.
- Prompts and the files it reads go to Google. Do not point it at secrets.
- `authentication required` means the user must run `agy login` on this machine. `agy usage` shows the remaining quota.

Treat the answer as a claim, not a fact: check each finding against the code before acting on it, and tell the user where you disagree.
