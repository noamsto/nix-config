--!strict
-- Marks busy tabs, counts their panes and drops tmux's style codes from names;
-- other tabs keep Tern's own title.

-- `tmux -CC` names a tab after its window, and tmux-og styles window names.
local STYLE = "#%[[^%]]*%]"

local function label(tab): string
	if tab.name then
		return (string.gsub(tab.name, STYLE, ""))
	end
	-- Agents lead their title with an icon-font glyph (UTF-8 EE xx xx or F3 xx xx xx),
	-- which Tern already draws as the tab's icon.
	local title = string.gsub(tab.title, "^\238[\128-\191][\128-\191]%s*", "")
	title = string.gsub(title, "^\243[\128-\191][\128-\191][\128-\191]%s*", "")
	if title ~= "" then
		return title
	end
	return string.match(tab.cwd, "([^/]+)/*$") or "~"
end

tern.chrome.tab_title(function(tab)
	local styled = tab.name and string.find(tab.name, STYLE)
	if not tab.busy and tab.panes < 2 and not styled then
		return nil
	end
	local text = label(tab)
	if tab.busy then
		text = "● " .. text
	end
	if tab.panes > 1 then
		text ..= ` ({tab.panes})`
	end
	return text
end)
