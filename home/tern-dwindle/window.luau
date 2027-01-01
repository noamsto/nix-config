--!strict
-- tmux-og's `prefix Enter`: split the focused block along its longer side.

-- Where Tern keeps its session daemon's socket.
local runtime = tern.getenv("XDG_RUNTIME_DIR")
local SOCKET = tern.getenv("TERN_DAEMON_SOCKET")
	or (if runtime then runtime .. "/tern" else "@configDir@") .. "/daemon.sock"

tern.command({
	id = "split",
	title = "Split by shape",
	icon = "terminal",
	run = function(cx)
		local target = cx.session:focused()
		if not target then
			return
		end
		-- The plugin API has no block sizes and `tern inspect` leaves out remote
		-- blocks; the window's own state has every visible one. Tern sets
		-- TERN_WINDOW_KEY, which picks this window.
		tern.process.run({ "@tern@", "ctl", "state" }, {
			timeout_ms = 1000,
			env = { TERN_PANE_SOCKET = SOCKET },
		}, function(result, cx)
			if not cx then
				return
			end
			local dir: Dir = "right"
			if result.status == 0 then
				local state = tern.json.decode(result.stdout)
				for _, pane in state.panes do
					-- A cell is about twice as tall as it is wide.
					if state.focused and pane.id == state.focused.id and pane.cols <= 2 * pane.rows then
						dir = "down"
					end
				end
			else
				tern.log.warn("no block size:", result.stderr)
			end
			cx.layout:split(target, dir)
		end)
	end,
})
