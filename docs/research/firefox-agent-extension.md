# An agent in the everyday Firefox profile

Researched 2026-12-22 for [#500](https://github.com/noamsto/nix-config/issues/500). Personal use.

## Recommendation

**Try [Foxwright](https://github.com/william-ricchiuti/FoxWright) (the store build from [AMO](https://addons.mozilla.org/firefox/addon/foxwright/)) on the everyday profile, with no remote-debugging port.**

It is the only add-on here found to combine all of these (read in source):

- It asks per site before the agent reads anything there, with a separate read-only level, and asks before its `navigate` tool opens an unapproved site. A clicked link, form submit or redirect can still load one with your cookies first (and carry data out in the URL); the agent cannot read or act there until you approve.
- It uses native messaging and an owner-only Unix socket with an HMAC handshake, so no web page can connect to it.
- Its agent tools reach only tabs in its own tab group, never private windows.
- It has no cookie, history or download permission, and the store build has no arbitrary-JS tool.

Settings to use:

- Leave site access on "ask", not "Allow all sites".
- Turn on "ask before sending, buying or deleting" (off by default). It is a safety net only: it matches English button labels and form submits, and a hostile or non-English page can get past it.
- Do not approve email or other account-recovery sites at all, not even read-only: reading a reset code is enough to take over an account. Banking: read-only at most.
- Set `FOXWRIGHT_TRUSTED=0` in the MCP server's environment, and do not open `--remote-debugging-port` on the everyday profile. Otherwise the MCP server connects to port 9222 by itself, and our `firefox-marionette` launchers already open it for the `automation` profile. That port gives any local process full control of that browser with no password.
- Pin the helper (`npx foxwright-firefox@0.9.1 setup`), not the latest version. The add-on itself auto-updates from AMO; turn that off for it in `about:addons` and review before updating.

What you accept with it:

- The repo dates from 2026-09, is effectively one author (71 of 80 commits; 8 more are by Claude), and AMO reported 31 average daily users.
- About 15,000 lines; the audit read the security paths, not all of it. The published AMO and npm artifacts were not compared with the source.
- Clicks and typing are synthetic DOM events (`isTrusted` is false). Some sites may ignore them.
- Whether it gets past the sites that block Playwright or Marionette today is **untested**. It avoids the `navigator.webdriver` flag (see below); sites can check other things.
- It is not a boundary against Claude Code itself: an agent with a shell runs as you and can read the helper's key or change its files.

If it fails on the sites that matter, keep using `chromium-claude` with Claude in Chrome for those. If it is too young to trust, build a small one (last section).

## Why not the current firefox-devtools MCP

`home/ai/mcp-servers.nix` runs `firefox-devtools-mcp`, now published by Mozilla as [`@mozilla/firefox-mcp`](https://github.com/mozilla/firefox-mcp). It drives Firefox through Marionette and WebDriver BiDi.

- Firefox reports `navigator.webdriver = true` while either Marionette or the Remote Agent is running automation ([`Navigator.cpp`](https://github.com/mozilla-firefox/firefox/blob/main/dom/base/Navigator.cpp), `Navigator::Webdriver`). Its README says the same.
- Its [`SECURITY.md`](https://github.com/mozilla/firefox-mcp/blob/main/SECURITY.md) says: "Never point the MCP server at your regular Firefox profile."

It stays the right tool for the dedicated `automation` profile.

## Comparison

Source was read, nothing was built or run. "Extra egress" means beyond the page content that every row sends to the model provider. All rows use synthetic input unless noted. User counts are AMO average daily users on 2026-12-22.

| Option | Can do | Maintenance, license | Permissions asked (short) | Extra egress | Injection and takeover risk | Release Firefox install |
|---|---|---|---|---|---|---|
| **Foxwright** (formerly Zenko) | Read, click, type, screenshot, upload, console, network. BiDi input if the port is open | Since 2026-09, pushed 2026-12-21, one author; Apache-2.0; 31 users | nativeMessaging, tabs, tabGroups, scripting, storage, alarms, webNavigation, webRequest, all URLs | None found (add-on auto-updates from AMO) | **Lower**: per-site approval. Injection marking is instruction text only; no hard block on typing secrets | AMO, Firefox 152+ |
| [claude-for-firefox](https://github.com/d7omdev/claude-for-firefox) | Read, click, type, screenshot, upload | Since 2026-11-30, one author; MIT | tabs, all URLs, cookies, containers, webRequest, nativeMessaging, clipboardWrite | None found | **Medium-high**: reading never asks, and a tab the agent opens is pre-approved | AMO (README) |
| [Foxhand](https://github.com/Aodaruma/foxhand) | Read, click, type, screenshot, history, bookmarks, downloads, **cookie read/write** | Fork, pushed 2026-11-29; MPL-2.0; 103 users | tabs, storage, nativeMessaging, bookmarks, history, downloads, sessions, cookies, all URLs | Fetches announcements from `foxhand.pages.dev` | **High**: no site list, HttpOnly cookies readable; local HTTP with token | AMO |
| [FoxPilot](https://github.com/balakumardev/foxpilot) | Read, click, type, JS, history, cookies, authenticated fetch | Since 2026-06; MIT; 82 users | tabs, tabGroups, history, storage, cookies, webRequest, localhost; optional all URLs | Feedback worker (model sets the approval flag); optional relay | **High**: extension WebSocket unauthenticated by default | AMO |
| [Claudezilla](https://github.com/boot-industries/claudezilla) | Read, click, type, screenshot, console, network, eval (off) | Pushed 2026-11-06; MIT; 475 users | nativeMessaging, tabs, all URLs, webRequest, storage | Donation page only | **High**: takes over any tab unprompted; the model sets its own domain list | AMO |
| [FoxMCP](https://github.com/ThinkerYzu/foxmcp) | JS (its only way to click or type), history delete, bookmarks, downloads, local files | Since 2025-09, pushed 2026-12-12; MIT | Very broad, including cookies, history, downloads, all URLs | None found | **High**: no auth on either localhost port | AMO (older version) |
| [browser-control-mcp](https://github.com/eyalzh/browser-control-mcp) | Tabs, history, page text, screenshot. **No click or type** | Since 2025-03, pushed 2026-08; MIT; 2,147 users | tabs, tabGroups, history, storage, activeTab; optional all URLs | None found | **Lowest capability**: per-domain consent to read, HMAC-signed messages; the socket accepts any connection | AMO |
| [Paxxio firefox-mcp](https://github.com/Paxxio-Pty-Ltd/firefox-mcp) | Read, click, type, screenshot, JS, fetch with cookies | 3 commits, 2026-12; MIT | tabs, all URLs, scripting, nativeMessaging, webRequest, tabGroups | None found | **Medium-high**: approvals exist, `javascript` bypasses them | Unsigned: not on release |
| [Kryspe browser-mcp](https://github.com/Kryspe/browser-mcp) | Read, click, type, screenshot, eval, cookies, history, downloads | 19 commits, 2026-12; MIT | all URLs, tabs, storage, cookies, history, bookmarks, downloads, webRequest | Add-on auto-updates from the author's GitHub | **High**: `eval` on by default; token and Origin check | Sign your own build |
| [nullthrix firefox-mcp-server](https://github.com/nullthrix/firefox-mcp-server) | Read, click, type on one armed tab | 13 commits; Apache-2.0 | tabs, activeTab, all URLs | None found | **High**: no token or Origin check; kills whatever holds its port | AMO (README) |
| [ClaudeCodeBrowser](https://github.com/nanogenomic/ClaudeCodeBrowser) | Read, click, type, screenshot, JS | Pushed 2026-08; MIT | activeTab, tabs, nativeMessaging, storage, all URLs | Auto-updates from GitHub | **High**: the model receives its own confirm token | Unsigned |
| [blueprint-mcp](https://github.com/railsblueprint/blueprint-mcp) | Read, click, type, screenshot, page-world JS, network headers including cookies | Pushed 2026-11-28; Apache-2.0 | tabs, management, scripting, webRequest, all URLs | Paid cloud relay after login | **High**: local socket has no token or Origin check | AMO (README) |
| [WebBrain](https://github.com/webbrain-one/webbrain) | Its own agent; Claude Code only delegates tasks to it | Active; GPL-3.0+; 295 users | Very broad, including cookies, identity, clipboard, all URLs | **Default LLM is its own cloud** (selectable) | **High**: second agent with its own provider | AMO |
| [Vulpine](https://github.com/msevaroli/vulpine) | Good controls, OS-level input | 2026-12; MIT | | | | **Windows only** |
| [Antoniojesus122 firefox-mcp](https://github.com/Antoniojesus122/firefox-mcp) | Trusted input via experiment API | 8 commits; MIT | | | | **Windows only** |
| Claude in Chrome | Baseline | Anthropic | | | Has Anthropic's own classifiers | **Chrome only** ([support article](https://support.claude.com/en/articles/12012173-get-started-with-claude-in-chrome)) |

Not audited: the many smaller projects a GitHub search returns, and "Browser for AI Agent" on AMO (it asks for about 30 permissions, including `debugger`, `cookies` and `browsingData`).

"Install" entries marked (README) were not confirmed against AMO.

## Risks that apply to every option

**Prompt injection.** Any page the agent reads can carry instructions, and in your profile they run against logged-in accounts. Anthropic's [own measurements](https://www.anthropic.com/research/prompt-injection-defenses) for Claude in Chrome with its safeguards still show a non-zero success rate (about 1% for Opus 4.5), and it says no browser agent is immune. Those figures do not transfer to third-party bridges, which presumably get the model's robustness but not the product's safeguards (inference).

**Account takeover.** Reading a webmail tab is enough to complete a password reset on another site the agent can use. Per-site approval is the control that matters; cookie access and arbitrary JS make it much weaker.

**What leaves the machine.** Whatever the agent reads or screenshots goes to the model provider.

**Site terms.** The terms bind the account whichever tool drives it. For example, [LinkedIn section 8.2](https://www.linkedin.com/legal/user-agreement) forbids "bots or other unauthorized automated methods". Anthropic's [Usage Policy](https://www.anthropic.com/legal/aup) holds you responsible for agent actions and forbids behaviour that circumvents another platform's guardrails or terms. Where a site blocks automation on purpose, check its terms before using any of these on it; the risk is losing the account.

## Building a small one

Shape, the same as the better projects above:

```
Claude Code --stdio--> MCP server --Unix socket--> native host <--stdio-- Firefox add-on
```

- **Add-on:** `nativeMessaging`, `tabs`, `scripting`, `storage` and host access. A content script returns a compact page snapshot with element refs and dispatches click and input events; `tabs.captureVisibleTab` gives screenshots.
- **Native host:** a [native manifest](https://developer.mozilla.org/en-US/docs/Mozilla/Add-ons/WebExtensions/Native_messaging) lists the add-on ID in `allowed_extensions`. Firefox starts the host and Claude Code starts the MCP server, so the two need a local channel between them. Prefer a 0600 Unix socket over a localhost WebSocket, which web pages can try to reach.
- **Controls, in the add-on where the model cannot change them:** per-origin approval, read-only sites, a stop button, no password fields, no eval.
- **Signing:** release Firefox needs a Mozilla-signed add-on; an [unlisted signature](https://extensionworkshop.com/documentation/publish/signing-and-distribution-overview/) covers personal use.
- **Nix:** package the host with its manifest and add it to `programs.firefox.nativeMessagingHosts`.

Estimate: roughly 1,000 to 3,000 lines. With an agent writing it, a working read/click/type version is one or two sessions; frames, shadow DOM, rich-text editors, the approval UI and a security review are likely several more. Excluded: trusted input and anything about bot detection. The payoff is a surface small enough to read whole.

## Before installing: check on the host

- The daily profile is managed by Home Manager, which already declares a native messaging host. Confirm Foxwright's setup can write its manifest into `~/.mozilla/native-messaging-hosts`; if not, declare it through `nativeMessagingHosts`.
- `setup --claude-code` runs `claude mcp add --scope user`. Declaring the server in Nix instead keeps it with the other MCP servers.
- Firefox must be 152 or newer, and `node` 20 or newer.
