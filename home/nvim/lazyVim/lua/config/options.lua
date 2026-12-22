-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here

vim.g.lazyvim_python_lsp = "pyrefly"
-- Prettier formats only in projects with a prettier config.
vim.g.lazyvim_prettier_needs_config = true
-- eslint's format-on-save runs before conform, so in a treefmt project it
-- would diverge from pre-commit.
vim.g.lazyvim_eslint_auto_format = vim.fn.executable("treefmt") == 0

local opt = vim.opt
-- opt.spelllang = { "en" }
opt.spelloptions = "camel"
opt.laststatus = 3

-- Hebrew (`xkb il`) layout: map each letter back to the Latin key on the same
-- physical key, so normal-mode motions work without switching layouts. Insert
-- mode is not affected, so typing still inserts Hebrew. Punctuation is left
-- unmapped, so the `w` motion has no key here: its `il` key is the apostrophe,
-- which normal mode already uses for marks (shift+w, W, moves by WORD instead).
-- Shifted letters need no entry either: `il` yields the Latin capitals there
-- (shift+g is G).
vim.o.langmap = "קe,רr,אt,טy,וu,ןi,םo,פp,"
  .. "שa,דs,גd,כf,עg,יh,חj,לk,ךl,"
  .. "זz,סx,בc,הv,נb,מn,צm"
-- Keep the translation to typed keys only, never to the rhs of a mapping.
vim.o.langremap = false

-- Floating window borders (applies to LSP hover, signature help, diagnostics, etc.)
vim.o.winborder = "rounded"

-- nvim's clipboard autodetect matches any binary named `lemonade`; on halo that
-- name belongs to AMD's Lemonade LLM server, not the SSH clipboard relay.
-- macOS never sets DISPLAY, so it keeps its native pbcopy/pbpaste provider.
-- Paste stays local: an OSC 52 read makes the terminal show a permission prompt
-- and blocks behind tmux. Tradeoff: "+p pastes the last nvim yank, not the
-- client clipboard; terminal paste still works.
if vim.fn.has("mac") == 0 and vim.env.DISPLAY == nil and vim.env.WAYLAND_DISPLAY == nil then
  local osc52 = require("vim.ui.clipboard.osc52")
  local function paste_unnamed()
    return { vim.fn.split(vim.fn.getreg('"'), "\n"), vim.fn.getregtype('"') }
  end
  vim.g.clipboard = {
    name = "OSC 52",
    copy = { ["+"] = osc52.copy("+"), ["*"] = osc52.copy("*") },
    paste = { ["+"] = paste_unnamed, ["*"] = paste_unnamed },
  }
end
