--!strict
-- tmux's `prefix [`: the focused block's scrollback in nvim, in a tab of its own
-- so that the block keeps its size. Tern's own snapshot has no color and opens
-- at the top.

tern.command({
	id = "open",
	title = "Open scrollback in nvim",
	icon = "terminal",
	run = function(cx)
		local id = cx.session:focused()
		if not id then
			return
		end
		-- On another machine nvim, `tern` and this script may all be missing.
		if cx.hosts:current().kind ~= "local" then
			cx:action("open_scrollback")
			return
		end
		cx.layout:new_tab({ command = `@view@ {id}`, agent = false })
	end,
})
