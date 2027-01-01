--!strict
-- Ctrl+hjkl between blocks, as tmux.conf's `is_vim` binds do it. The chords are
-- in settings.json: Tern's own ctrl+j and ctrl+k would shut out a plugin's.

local TERN = "@tern@"

-- Programs that use these keys themselves get them instead.
local TAKES_KEYS = {
	vi = true, vim = true, nvim = true, vimdiff = true, view = true,
	fzf = true, tmux = true,
}

local function takes_keys(line: string): boolean
	for word in string.gmatch(line, "%S+") do
		if not string.find(word, "=", 1, true) and word ~= "sudo" and word ~= "command" and word ~= "env" then
			return TAKES_KEYS[string.match(word, "([^/]+)$") or word] == true
		end
	end
	return false
end

-- Tern starts a block's command as `fish -c "nvim …"`, and fish stays the
-- foreground group's leader.
local function command_line(process): string
	local argv = process.argv or {}
	for i, arg in argv do
		if arg == "-c" and argv[i + 1] and string.match(process.name, "sh$") then
			return argv[i + 1]
		end
	end
	return process.name
end

-- Registered after load: a reload drops settings.json chords that name this
-- plugin until the keymap is rebuilt, which a run-time registration does.
tern.timer(0, function()
	for _, dir in { { "left", "\8" }, { "down", "\10" }, { "up", "\11" }, { "right", "\12" } } do
		local name, byte = dir[1], dir[2]
		tern.command({
			id = name,
			title = `Focus block {name}, or send the key to vim or tmux`,
			icon = "terminal",
			run = function(cx)
				local id = cx.session:focused()
				local pane = id and cx.session:pane(id)
				if pane and pane.running and takes_keys(pane.running.line) then
					cx:run(id, byte)
					return
				end
				-- A block started with a command is an "agent", whatever it runs.
				local shell = pane and (pane.kind == "terminal" or pane.kind == "agent")
				if not shell or pane.running then
					cx:action("focus_pane:" .. name)
					return
				end
				-- A prompt, or a program no shell reports (`tern split -- nvim`), which
				-- can also claim `at_prompt`: ask for the process.
				tern.process.run({ TERN, "process", tostring(id), "--json" }, { timeout_ms = 500 }, function(result, cx)
					if not cx then
						return
					end
					local fg = result.status == 0 and tern.json.decode(result.stdout).foreground
					if fg and takes_keys(command_line(fg)) then
						cx:run(id, byte)
					else
						cx:action("focus_pane:" .. name)
					end
				end)
			end,
		})
	end
end)
