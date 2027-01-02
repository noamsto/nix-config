-- Shows a file of terminal output with its SGR colors as highlights. A plain
-- buffer rather than nvim_open_term, which breaks long lines at the window's
-- width, so that a yank gets them whole.
local ns = vim.api.nvim_create_namespace("scrollback")

vim.o.clipboard = "unnamedplus"
vim.o.termguicolors = true
vim.o.ignorecase = true
vim.o.smartcase = true
vim.o.laststatus = 0
vim.o.title = true
vim.o.titlestring = "scrollback"
vim.o.linebreak = false
vim.o.swapfile = false
vim.o.shadafile = "NONE"
vim.o.modeline = false
-- The terminal's own background and text color.
vim.api.nvim_set_hl(0, "Normal", {})

local flags = {
  [1] = "bold", [2] = "dim", [3] = "italic", [4] = "underline",
  [7] = "reverse", [9] = "strikethrough",
}
local clears = {
  [22] = { "bold", "dim" }, [23] = { "italic" }, [24] = { "underline" },
  [27] = { "reverse" }, [29] = { "strikethrough" },
}

-- Palette colors stay indices, so they follow the terminal's theme.
local function set_color(pen, key, value, indexed)
  pen[key] = value
  pen[key .. "_indexed"] = indexed or nil
end

local function apply(pen, params)
  local codes = {}
  for field in (params .. ";"):gmatch("(.-);") do
    -- `4:3` is an underline style, `4:0` none; `38:2::r:g:b` has an empty slot.
    local sub = vim.split(field, ":", { plain = true })
    if sub[1] == "4" and sub[2] then
      codes[#codes + 1] = sub[2] == "0" and 24 or 4
    else
      if sub[2] == "2" and #sub > 5 then
        table.remove(sub, 3)
      end
      for _, code in ipairs(sub) do
        codes[#codes + 1] = tonumber(code) or 0
      end
    end
  end

  local i = 1
  while i <= #codes do
    local code = codes[i]
    if code == 0 then
      pen = {}
    elseif flags[code] then
      pen[flags[code]] = true
    elseif clears[code] then
      for _, name in ipairs(clears[code]) do
        pen[name] = nil
      end
    elseif code >= 30 and code <= 37 then
      set_color(pen, "fg", code - 30, true)
    elseif code >= 40 and code <= 47 then
      set_color(pen, "bg", code - 40, true)
    elseif code >= 90 and code <= 97 then
      set_color(pen, "fg", code - 82, true)
    elseif code >= 100 and code <= 107 then
      set_color(pen, "bg", code - 92, true)
    elseif code == 39 then
      set_color(pen, "fg", nil)
    elseif code == 49 then
      set_color(pen, "bg", nil)
    elseif code == 38 or code == 48 or code == 58 then
      local key = code == 38 and "fg" or code == 48 and "bg" or nil
      if codes[i + 1] == 5 then
        if key then
          set_color(pen, key, codes[i + 2], true)
        end
        i = i + 2
      elseif codes[i + 1] == 2 then
        local r, g, b = codes[i + 2], codes[i + 3], codes[i + 4]
        if key and b then
          set_color(pen, key, r * 65536 + g * 256 + b)
        end
        i = i + 4
      end
    end
    i = i + 1
  end
  return pen
end

local groups, count = {}, 0
local function group(pen)
  if not next(pen) then
    return nil
  end
  local parts = {}
  for key, value in pairs(pen) do
    parts[#parts + 1] = key .. "=" .. tostring(value)
  end
  table.sort(parts)
  local id = table.concat(parts, ",")
  if not groups[id] then
    count = count + 1
    groups[id] = "Scrollback" .. count
    vim.api.nvim_set_hl(0, groups[id], pen)
  end
  return groups[id]
end

local function show(path)
  local lines, marks, pen, hl = {}, {}, {}, nil
  for raw in io.lines(path) do
    -- Links and other OSC strings, ended by BEL or ST.
    raw = raw:gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\7\27]*\27\\", "")
    local out, width, from = {}, 0, 1
    while true do
      local start, stop, params, final = raw:find("\27%[([%d;:]*)([%a])", from)
      local text = raw:sub(from, (start or 0) - 1)
      if text ~= "" then
        out[#out + 1] = text
        if hl then
          marks[#marks + 1] = { #lines, width, width + #text, hl }
        end
        width = width + #text
      end
      if not start then
        break
      end
      if final == "m" then
        pen = apply(pen, params)
        hl = group(pen)
      end
      from = stop + 1
    end
    lines[#lines + 1] = table.concat(out)
  end
  while #lines > 1 and not lines[#lines]:find("%S") do
    lines[#lines] = nil
  end

  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  for _, mark in ipairs(marks) do
    if mark[1] < #lines then
      vim.api.nvim_buf_set_extmark(0, ns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
    end
  end
  vim.bo.buftype = "nofile"
  vim.bo.modifiable = false
  vim.keymap.set("n", "q", "<Cmd>qall!<CR>", { buffer = true, nowait = true })
  vim.cmd("normal! G0zb")
end

vim.api.nvim_create_autocmd("VimEnter", {
  callback = function()
    show(vim.env.TERN_SCROLLBACK)
  end,
})
