-- Player Voxelibre Physics API - chat commands

local U, api = ...
local S = core.get_translator and core.get_translator("player_voxelibre_physics_api")
if not S then
	S = function(str, ...)
		local args = {...}
		return (str:gsub("@(%d)", function(n) return tostring(args[tonumber(n)]) end))
	end
end

core.register_privilege("ragdoll", {
	description = "Allows using /ragdoll and /ragdollclone (only enforced when the require_priv setting is enabled)",
	give_to_singleplayer = true,
	give_to_admin = true,
})

core.register_privilege("ragdoll_admin", {
	description = "Allows ragdolling, locking and unlocking OTHER players (/ragdoll <name>, /ragdoll lock <name>)",
	give_to_singleplayer = true,
	give_to_admin = true,
})

local function allowed(name)
	if U.setting_bool("require_priv", false) then
		return core.check_player_privs(name, {ragdoll = true})
	end
	return true
end

local function is_admin(name)
	return core.check_player_privs(name, {server = true}) or core.check_player_privs(name, {ragdoll_admin = true})
end

core.register_chatcommand("ragdoll", {
	params = "[player] | lock [player] | unlock [player] | locks",
	description = S("Turn yourself into a physics ragdoll; use it again to get up. "
		.. "'lock' keeps a player in ragdoll until unlocked (prank your friends!). "
		.. "Doing it to other players needs the ragdoll_admin (or server) privilege."),
	func = function(name, param)
		local word, rest = param:match("^%s*(%S*)%s*(.-)%s*$")
		word = word or ""

		-- /ragdoll locks
		if word == "locks" then
			local list = {}
			for n, by in pairs(api.get_locked_players()) do list[#list + 1] = n .. " (by " .. by .. ")" end
			table.sort(list)
			return true, #list > 0 and S("Locked in ragdoll: @1", table.concat(list, ", ")) or S("Nobody is locked.")
		end

		-- /ragdoll lock [player]   /ragdoll unlock [player]
		if word == "lock" or word == "unlock" then
			local target = rest ~= "" and rest or name
			if target ~= name and not is_admin(name) then
				return false, S("You need the 'ragdoll_admin' privilege to do that to other players.")
			end
			if target == name and not allowed(name) then return false, S("You need the 'ragdoll' privilege.") end
			if word == "lock" then
				if not core.get_player_by_name(target) then return false, S("Player not found: @1", target) end
				api.lock_ragdoll(target, name)
				if target ~= name then
					core.chat_send_player(target, S("You are stuck as a ragdoll until somebody unlocks you."))
				end
				return true, S("@1 is locked in ragdoll. (/ragdoll unlock @1)", target)
			end
			local by = api.is_ragdoll_locked(target)
			if not by then return false, S("@1 is not locked.", target) end
			if by ~= name and not is_admin(name) then
				return false, S("@1 locked you; only they or an admin can unlock you.", by)
			end
			api.unlock_ragdoll(target)
			if target ~= name then
				core.chat_send_player(target, S("You are unlocked. Type /ragdoll to get up."))
			end
			return true, S("@1 is unlocked (they can get up with /ragdoll).", target)
		end

		-- /ragdoll [player]
		local target = name
		if word ~= "" and word ~= name then
			if not is_admin(name) then
				return false, S("You need the 'ragdoll_admin' privilege to ragdoll other players.")
			end
			target = word
		elseif not allowed(name) then
			return false, S("You need the 'ragdoll' privilege.")
		end
		local player = core.get_player_by_name(target)
		if not player then return false, S("Player not found: @1", target) end

		if api.is_ragdoll(player) then
			local by = api.is_ragdoll_locked(target)
			local ok = api.stop_ragdoll(player, "command")
			if not ok then
				return false, (target == name) and S("You are locked in ragdoll@1.", by and (" (by " .. by .. ")") or "")
					or S("@1 is locked. Use /ragdoll unlock @1 first.", target)
			end
			return true, (target == name) and S("You got back up.") or S("@1 got back up.", target)
		end
		local rd, err = api.start_ragdoll(player)
		if not rd then return false, S("Can't ragdoll: @1", tostring(err)) end
		return true, (target == name) and S("Ragdoll! Type /ragdoll again to get up.")
			or S("@1 is now a ragdoll.", target)
	end,
})

core.register_chatcommand("ragdollclone", {
	params = "create | remove | list",
	description = S("Create a ragdoll clone of yourself (same skin, not controlled, "
		.. "can be punched around), or remove all your clones. \"list\" shows them."),
	func = function(name, param)
		if not allowed(name) then return false, S("You need the 'ragdoll' privilege.") end
		local player = core.get_player_by_name(name)
		if not player then return false end
		param = param:trim():lower()
		if param == "create" then
			local rd, err = api.spawn_clone(player)
			if not rd then return false, tostring(err) end
			return true, S("Clone created. Punch it! (@1 active)", #api.get_clones(player))
		elseif param == "remove" then
			local n = api.remove_clones(player)
			return true, S("Removed @1 clone(s).", n)
		elseif param == "list" then
			local list = api.get_clones(player)
			if #list == 0 then return true, S("You have no clones.") end
			local out = {}
			for i, c in ipairs(list) do
				local p = c:get_pos()
				out[#out + 1] = ("#%d at (%d, %d, %d)%s"):format(i, p.x, p.y, p.z, c:is_asleep() and " [resting]" or "")
			end
			return true, table.concat(out, "\n")
		end
		return false, S("Usage: /ragdollclone create | remove | list")
	end,
})

-- ---------------------------------------------------------------- rope style --

local function describe(style)
	local parts = {}
	parts[#parts + 1] = "color=" .. (style.color or "default")
	parts[#parts + 1] = "visible=" .. tostring(style.visible ~= false)
	parts[#parts + 1] = "thickness=" .. tostring(style.thickness or 1)
	parts[#parts + 1] = "glow=" .. tostring(style.glow or 0)
	return table.concat(parts, ", ")
end

local function color_names()
	local t = {}
	for k in pairs(api.rope_colors) do t[#t + 1] = k end
	table.sort(t)
	return table.concat(t, ", ")
end

core.register_chatcommand("ropestyle", {
	params = "color <name|#hex> | invisible [on|off] | thickness <0.3-4> | glow <0-14> | reset | show",
	description = S("Customize the ropes YOU create (everybody sees your colour; invisible ropes are drawn for nobody). "
		.. "Colours: @1 or any #rrggbb.", color_names()),
	func = function(name, param)
		local player = core.get_player_by_name(name)
		if not player then return false end
		local style = api.get_player_rope_style(player)
		local cmd, arg = param:match("^%s*(%S*)%s*(.-)%s*$")
		cmd = (cmd or ""):lower()
		if cmd == "" or cmd == "show" then
			return true, S("Your rope style: @1", describe(style))
		elseif cmd == "reset" then
			api.set_player_rope_style(player, nil)
			return true, S("Rope style reset.")
		elseif cmd == "color" or cmd == "colour" then
			if arg == "default" or arg == "" then
				style.color = nil
			else
				local hex = api.parse_color(arg)
				if not hex then return false, S("Unknown colour. Try: @1 or #rrggbb", color_names()) end
				style.color = hex
			end
		elseif cmd == "invisible" then
			style.visible = (arg:lower() == "off")
		elseif cmd == "thickness" then
			local n = tonumber(arg)
			if not n then return false, S("Usage: /ropestyle thickness <0.3-4>") end
			style.thickness = math.max(0.3, math.min(4, n))
		elseif cmd == "glow" then
			local n = tonumber(arg)
			if not n then return false, S("Usage: /ropestyle glow <0-14>") end
			style.glow = math.max(0, math.min(14, math.floor(n)))
		else
			return false, S("Usage: /ropestyle color <name|#hex> | invisible [on|off] | thickness <n> | glow <n> | reset | show")
		end
		api.set_player_rope_style(player, style)
		return true, S("Rope style: @1", describe(style))
	end,
})

core.register_chatcommand("ropecolor", {
	params = "<name|#hex|default>",
	description = S("Shortcut for /ropestyle color"),
	func = function(name, param)
		local cmd = core.registered_chatcommands["ropestyle"]
		return cmd.func(name, "color " .. param)
	end,
})
