{
  lib,
  osConfig,
  pkgs,
  ...
}: let
  geminiCfg = osConfig.nix-config.voxtype.gemini;
  geminiActive = geminiCfg.enable && geminiCfg.keyFile != null;
  # Offline Parakeet fallback for when Gemini Transcribe is unreachable
  parakeetFallbackBind = lib.optionalString geminiActive ''hl.bind(mainMod .. " + ALT + SHIFT + A", hl.dsp.exec_cmd("voxtype record toggle --model parakeet-tdt-0.6b-v3"))'';
  terminal = "kitty";
  fileManager = "${lib.getExe pkgs.thunar}";
  browser = "${lib.getExe pkgs.firefox} -P personal";
  ytm = "${lib.getExe pkgs.ytm-rs}";
  aegis-lock-guard = import ../scripts/aegis-lock-scripts.nix {inherit pkgs;} "aegis-lock-guard";

  # Run a program only if it's not already running
  runOnce = program: let
    progName = baseNameOf program;
  in "pgrep -f ${progName} || ${program}";
in {
  wayland.windowManager.hyprland.extraLuaFiles."bindings".content = ''
    local mainMod = "SUPER"

    -- A shown special workspace (comm, magic) covers the regular one; the
    -- launcher and workspace keys hide it first, so their window isn't
    -- opened or focused behind it.
    local function hideSpecial()
      local special = hl.get_active_special_workspace()
      if special then
        hl.dispatch(hl.dsp.workspace.toggle_special((special.name:gsub("^special:", ""))))
      end
      return special ~= nil
    end

    local function focusWorkspace(ws)
      return function()
        hideSpecial()
        hl.dispatch(hl.dsp.focus({ workspace = ws }))
      end
    end

    -- ws: the workspace window_rule.nix sends the app to. Leaving a special
    -- workspace lands there, and if a window whose class matches the Lua
    -- pattern `class` is already on it, that is the destination: nothing new
    -- is launched. Elsewhere the launch stays where you are.
    local function launch(cmd, ws, class)
      return function()
        if hideSpecial() and ws then
          hl.dispatch(hl.dsp.focus({ workspace = ws }))
          if class then
            for _, w in ipairs(hl.get_windows({ workspace = ws })) do
              if w.class:match(class) then
                return
              end
            end
          end
        end
        hl.dispatch(hl.dsp.exec_cmd(cmd))
      end
    end

    -- === APPLICATION LAUNCHERS ===
    hl.bind(mainMod .. " + C", launch("${terminal} --single-instance --instance-group=hypr", 1, "^kitty$"))
    hl.bind(mainMod .. " + E", launch("${fileManager}"))
    hl.bind(mainMod .. " + B", launch("${browser}", 2, "^firefox$"))
    hl.bind(mainMod .. " + A", launch("sesh-launcher", 1))
    hl.bind(mainMod .. " + N", launch("obsidian"))
    hl.bind(mainMod .. " + Y", launch("${ytm}", 9, "^ytm%-rs$"))
    hl.bind(mainMod .. " + SHIFT + V", launch("pavucontrol"))

    -- === WINDOW MANAGEMENT ===
    -- In a shown special workspace SUPER+Q hides it: its apps stay running there.
    hl.bind(mainMod .. " + Q", function()
      if not hideSpecial() then
        hl.dispatch(hl.dsp.window.close())
      end
    end)
    hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen({ mode = 1 }))       -- maximize (with gaps)
    hl.bind(mainMod .. " + SHIFT + F", hl.dsp.window.fullscreen({ mode = 0 })) -- true fullscreen
    hl.bind(mainMod .. " + P", hl.dsp.window.pseudo())
    hl.bind(mainMod .. " + R", hl.dsp.layout("togglesplit"))
    -- Smart toggle floating: tiled -> float + resize 65% + center;
    -- floating -> just unfloat and let the tiling layout size it. In-process,
    -- so no subprocess/jq on the keypress. hl.dsp.window.resize takes numbers
    -- (no percent form), so compute pixels from the focused monitor's logical
    -- size (physical / scale).
    hl.bind(mainMod .. " + T", function()
      local w = hl.get_active_window()
      if not w then
        return
      end
      local wasFloating = w.floating

      hl.dispatch(hl.dsp.window.float({ action = "toggle" }))

      if not wasFloating then
        local m = hl.get_active_monitor()
        if m then
          hl.dispatch(hl.dsp.window.resize({
            x = math.floor(m.width / m.scale * 0.65),
            y = math.floor(m.height / m.scale * 0.65),
          }))
        end
        hl.dispatch(hl.dsp.window.center())
      end
    end)
    hl.bind(mainMod .. " + SHIFT + T", hl.dsp.window.center())

    -- === CLIPBOARD / VICINAE ===
    hl.bind(mainMod .. " + V", hl.dsp.exec_cmd("vicinae vicinae://launch/clipboard/history"))
    hl.bind("ALT + SPACE", hl.dsp.exec_cmd("vicinae vicinae://toggle"))

    -- === SYSTEM ===
    hl.bind(mainMod .. " + ALT + L", hl.dsp.exec_cmd("${lib.getExe aegis-lock-guard}"))
    hl.bind(mainMod .. " + ALT + T", hl.dsp.exec_cmd("theme-toggle toggle"))
    hl.bind(mainMod .. " + ALT + K", hl.dsp.exec_cmd("system-awake toggle-last"))
    -- Session/logout menu (Noctalia)
    hl.bind(mainMod .. " + Escape", hl.dsp.exec_cmd("noctalia-ipc panel-toggle session"))

    -- Peek the bar above a fullscreen window: flip it between Noctalia's
    -- default "top" (hidden on fullscreen) and "overlay" (above it).
    local barOverlay = false
    hl.bind(mainMod .. " + SHIFT + B", function()
      barOverlay = not barOverlay
      hl.dispatch(hl.dsp.exec_cmd("noctalia-ipc bar-layer-set " .. (barOverlay and "overlay" or "top")))
    end)

    -- === FOCUS MOVEMENT (SUPER+hjkl) ===
    hl.bind(mainMod .. " + H", hl.dsp.focus({ direction = "left" }))
    hl.bind(mainMod .. " + L", hl.dsp.focus({ direction = "right" }))
    hl.bind(mainMod .. " + K", hl.dsp.focus({ direction = "up" }))
    hl.bind(mainMod .. " + J", hl.dsp.focus({ direction = "down" }))

    -- === WORKSPACE SWITCHING (SUPER+[1-9]) ===
    hl.bind(mainMod .. " + 1", focusWorkspace(1))
    hl.bind(mainMod .. " + 2", focusWorkspace(2))
    hl.bind(mainMod .. " + 3", focusWorkspace(3))
    hl.bind(mainMod .. " + 4", focusWorkspace(4))
    hl.bind(mainMod .. " + 5", focusWorkspace(5))
    hl.bind(mainMod .. " + 6", focusWorkspace(6))
    hl.bind(mainMod .. " + 7", focusWorkspace(7))
    hl.bind(mainMod .. " + 8", focusWorkspace(8))
    hl.bind(mainMod .. " + 9", focusWorkspace(9))

    -- Quick workspace shortcuts
    hl.bind(mainMod .. " + D", focusWorkspace(1)) -- Development (kitty)
    hl.bind(mainMod .. " + W", focusWorkspace(2)) -- Web (browsers)

    -- Cycle through windows (Tab)
    hl.bind(mainMod .. " + Tab", hl.dsp.window.cycle_next())
    hl.bind(mainMod .. " + Tab", hl.dsp.window.bring_to_top())
    hl.bind(mainMod .. " + SHIFT + Tab", hl.dsp.window.cycle_next({ next = false }))
    hl.bind(mainMod .. " + SHIFT + Tab", hl.dsp.window.bring_to_top())

    -- Scroll through non-empty workspaces on current monitor
    hl.bind(mainMod .. " + SHIFT + L", hl.dsp.focus({ workspace = "m+1" }))
    hl.bind(mainMod .. " + SHIFT + H", hl.dsp.focus({ workspace = "m-1" }))
    hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "m+1" }))
    hl.bind(mainMod .. " + mouse_up", hl.dsp.focus({ workspace = "m-1" }))

    -- Special workspace (scratchpad)
    hl.bind(mainMod .. " + S", hl.dsp.workspace.toggle_special("magic"))
    hl.bind(mainMod .. " + M", hl.dsp.window.move({ workspace = "special:magic" }))

    -- Messaging special workspace (zapfast, Telegram)
    hl.bind(mainMod .. " + X", hl.dsp.workspace.toggle_special("comm"))
    hl.bind(mainMod .. " + SHIFT + X", hl.dsp.window.move({ workspace = "special:comm" }))

    -- === MOVE WINDOW TO WORKSPACE (SUPER+SHIFT+[1-9]) ===
    hl.bind(mainMod .. " + SHIFT + 1", hl.dsp.window.move({ workspace = 1 }))
    hl.bind(mainMod .. " + SHIFT + 2", hl.dsp.window.move({ workspace = 2 }))
    hl.bind(mainMod .. " + SHIFT + 3", hl.dsp.window.move({ workspace = 3 }))
    hl.bind(mainMod .. " + SHIFT + 4", hl.dsp.window.move({ workspace = 4 }))
    hl.bind(mainMod .. " + SHIFT + 5", hl.dsp.window.move({ workspace = 5 }))
    hl.bind(mainMod .. " + SHIFT + 6", hl.dsp.window.move({ workspace = 6 }))
    hl.bind(mainMod .. " + SHIFT + 7", hl.dsp.window.move({ workspace = 7 }))
    hl.bind(mainMod .. " + SHIFT + 8", hl.dsp.window.move({ workspace = 8 }))
    hl.bind(mainMod .. " + SHIFT + 9", hl.dsp.window.move({ workspace = 9 }))
    hl.bind(mainMod .. " + SHIFT + D", hl.dsp.window.move({ workspace = 1 }))
    hl.bind(mainMod .. " + SHIFT + W", hl.dsp.window.move({ workspace = 2 }))

    -- === WINDOW POSITION (SUPER+CTRL+hjkl) ===
    hl.bind(mainMod .. " + CTRL + H", hl.dsp.window.move({ direction = "left" }))
    hl.bind(mainMod .. " + CTRL + L", hl.dsp.window.move({ direction = "right" }))
    hl.bind(mainMod .. " + CTRL + K", hl.dsp.window.move({ direction = "up" }))
    hl.bind(mainMod .. " + CTRL + J", hl.dsp.window.move({ direction = "down" }))

    -- Move window between monitors
    hl.bind(mainMod .. " + CTRL + SHIFT + H", hl.dsp.window.move({ monitor = "l" }))
    hl.bind(mainMod .. " + CTRL + SHIFT + L", hl.dsp.window.move({ monitor = "r" }))

    -- === QUICK RESIZE ===
    hl.bind(mainMod .. " + equal", hl.dsp.exec_cmd("window-resize grow"))
    hl.bind(mainMod .. " + minus", hl.dsp.exec_cmd("window-resize shrink"))

    -- === SCREENSHOTS ===
    -- Print is remapped from SUPER+SHIFT+S via xremap
    hl.bind("Print", hl.dsp.exec_cmd("screenshot-area"))
    hl.bind("ALT + SHIFT + S", hl.dsp.exec_cmd("screenshot-menu"))

    -- === SCREEN RECORDING (press again to stop) ===
    hl.bind(mainMod .. " + SHIFT + R", hl.dsp.exec_cmd("record-screen mp4"))
    hl.bind(mainMod .. " + SHIFT + G", hl.dsp.exec_cmd("record-screen gif"))

    -- === ACCESSIBILITY ===
    hl.bind(mainMod .. " + SHIFT + O", hl.dsp.exec_cmd("normcap"))
    hl.bind(mainMod .. " + ALT + A", hl.dsp.exec_cmd("voxtype record toggle"))
    ${parakeetFallbackBind}
    hl.bind(mainMod .. " + SHIFT + A", hl.dsp.exec_cmd("sherpa-dictate toggle"))
    -- xremap emits KEY_F13 when Right Alt is tapped rather than held, but xkb
    -- maps that keycode to the XF86Tools keysym, and Hyprland matches on
    -- keysyms. Binding "F13" here silently never fires.
    hl.bind("XF86Tools", hl.dsp.exec_cmd("sherpa-dictate toggle"))

    -- Media: launch YTM if not running
    hl.bind("XF86AudioPlay", hl.dsp.exec_cmd("${runOnce ytm}"))

    -- === MOUSE BINDS ===
    hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
    hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })
    hl.bind(mainMod .. " + ALT + mouse:272", hl.dsp.window.resize(), { mouse = true })

    -- === MEDIA / VOLUME (locked — work on lockscreen) ===
    hl.bind("XF86AudioPlay", hl.dsp.exec_cmd("playerctl play-pause"), { locked = true })
    hl.bind("XF86AudioPrev", hl.dsp.exec_cmd("playerctl previous"), { locked = true })
    hl.bind("XF86AudioNext", hl.dsp.exec_cmd("playerctl next"), { locked = true })
    hl.bind("XF86AudioMute", hl.dsp.exec_cmd("volume-control --toggle"), { locked = true })
    hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd("volume-control --toggle-mic"), { locked = true })

    -- === VOLUME / BRIGHTNESS (locked + repeating) ===
    hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("volume-control --inc"), { locked = true, repeating = true })
    hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("volume-control --dec"), { locked = true, repeating = true })
    hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd("brightness-control --inc"), { locked = true, repeating = true })
    hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("brightness-control --dec"), { locked = true, repeating = true })

    -- === WINDOW RESIZE (arrow keys, repeating) ===
    hl.bind(mainMod .. " + left", hl.dsp.window.resize({ x = -20, y = 0, relative = true }), { repeating = true })
    hl.bind(mainMod .. " + right", hl.dsp.window.resize({ x = 20, y = 0, relative = true }), { repeating = true })
    hl.bind(mainMod .. " + up", hl.dsp.window.resize({ x = 0, y = -20, relative = true }), { repeating = true })
    hl.bind(mainMod .. " + down", hl.dsp.window.resize({ x = 0, y = 20, relative = true }), { repeating = true })
  '';

  # KDE-style screen zoom with smooth easing, in-process. Replaces the zoom-step
  # script, which spawned an hyprctl per animation frame (~60/s) plus a mkdir
  # lock and two /tmp state files. A single hl.timer eases cursor:zoom_factor
  # toward the target and disables itself once it arrives. current/target persist
  # as module upvalues across keypresses (no /tmp state).
  wayland.windowManager.hyprland.extraLuaFiles."zoom".content = ''
    local MIN, MAX, STEP = 1.0, 5.0, 0.5
    local FRAME_MS = 16

    local current, target = MIN, MIN
    local timer = nil

    local function tick()
      local diff = target - current
      -- Close enough: snap, apply, and stand the timer down.
      if math.abs(diff) < 0.001 then
        current = target
        hl.config({ cursor = { zoom_factor = current } })
        if timer then
          timer:set_enabled(false)
        end
        return
      end
      -- Ease ~33% of the remaining distance per frame.
      current = current + diff / 3
      hl.config({ cursor = { zoom_factor = current } })
    end

    local function zoom(action)
      if action == "in" then
        target = math.min(target + STEP, MAX)
      elseif action == "out" then
        target = math.max(target - STEP, MIN)
      else
        target = MIN
      end

      if not timer then
        timer = hl.timer(tick, { timeout = FRAME_MS, type = "repeat" })
      else
        timer:set_enabled(true)
      end
    end

    hl.bind("SUPER + CTRL + mouse_down", function()
      zoom("in")
    end)
    hl.bind("SUPER + CTRL + mouse_up", function()
      zoom("out")
    end)
    hl.bind("SUPER + CTRL + 0", function()
      zoom("reset")
    end)
  '';
}
