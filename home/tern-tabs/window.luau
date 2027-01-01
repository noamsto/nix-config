--!strict
-- Marks busy tabs and counts their panes; other tabs keep Tern's own title.

local function label(tab): string
	if tab.name then
		return tab.name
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
	if not tab.busy and tab.panes < 2 then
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
