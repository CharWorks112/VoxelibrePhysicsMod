-- Player Voxelibre Physics API - hold right-click on a ragdoll to drag it.
--
-- Point at a ragdoll body part (a clone, a corpse, a ragdolled player), HOLD the
-- right mouse button and the part follows where you look; let go to throw it.
-- Items in the group `pvp_no_drag` (e.g. a rope) disable dragging while wielded.

local U, api = ...

local drags = {}     -- player name -> {rd=, part=, dist=}
local pending = {}   -- player name -> {rd=, part=, dist=, t=}
local was_down = {}
local filters = {}

function api.register_can_drag(f) table.insert(filters, f) end

local function eye_pos(player)
	local p = player:get_pos()
	local h = player:get_properties().eye_height or 1.625
	return {x = p.x, y = p.y + h, z = p.z}
end

-- Start dragging manually (dist = how far in front of the eyes the part is held).
function api.start_drag(player, rd, part, dist)
	local name = player:get_player_name()
	api.stop_drag(player)
	drags[name] = {rd = rd, part = part,
		dist = U.clamp(dist or 3, 1.2, U.setting_number("drag_range", 6))}
	rd:wake()
	return true
end

function api.stop_drag(player)
	local name = type(player) == "string" and player or player:get_player_name()
	local d = drags[name]
	if d then
		if not d.rd.removed then d.rd:release_part(d.part) end
		drags[name] = nil
		return true
	end
	return false
end

function api.get_drag(player)
	local name = type(player) == "string" and player or player:get_player_name()
	return drags[name]
end

local function can_drag(player, rd, part)
	if not U.setting_bool("drag", true) then return false end
	if api.is_ragdoll(player) and U.setting_bool("block_interaction", true) then return false end
	if rd.kind == "player" and not U.setting_bool("drag_players", true) then return false end
	local wield = player:get_wielded_item()
	if wield and core.get_item_group(wield:get_name(), "pvp_no_drag") > 0 then return false end
	for _, f in ipairs(filters) do
		if f(player, rd, part) == false then return false end
	end
	return true
end

local function find_target(player)
	local eye = eye_pos(player)
	local dir = player:get_look_dir()
	local range = U.setting_number("drag_range", 6)
	local to = {x = eye.x + dir.x * range, y = eye.y + dir.y * range, z = eye.z + dir.z * range}
	for pt in core.raycast(eye, to, true, false) do
		if pt.type == "object" then
			local le = pt.ref:get_luaentity()
			if le and le._rd and not le._rd.removed and le._part then
				local ip = pt.intersection_point or pt.ref:get_pos()
				local d = U.length(ip.x - eye.x, ip.y - eye.y, ip.z - eye.z)
				return le._rd, le._part, d
			end
		end
	end
end

core.register_globalstep(function(dt)
	local delay = U.setting_number("drag_delay", 0.25)
	for _, player in ipairs(core.get_connected_players()) do
		local name = player:get_player_name()
		local down = player:get_player_control().place
		local drag = drags[name]

		if down then
			if drag then
				if drag.rd.removed then
					drags[name] = nil
				else
					local eye = eye_pos(player)
					local d = player:get_look_dir()
					drag.rd:pull_part(drag.part, {
						x = eye.x + d.x * drag.dist,
						y = eye.y + d.y * drag.dist,
						z = eye.z + d.z * drag.dist,
					}, U.setting_number("drag_strength", 0.35))
				end
			elseif pending[name] then
				local p = pending[name]
				p.t = p.t + dt
				if p.rd.removed then
					pending[name] = nil
				elseif p.t >= delay then
					pending[name] = nil
					if can_drag(player, p.rd, p.part) then
						api.start_drag(player, p.rd, p.part, p.dist)
					end
				end
			elseif not was_down[name] then
				local rd, part, dist = find_target(player)
				if rd and can_drag(player, rd, part) then
					pending[name] = {rd = rd, part = part, dist = dist, t = 0}
				end
			end
		else
			if drag then api.stop_drag(player) end
			pending[name] = nil
		end
		was_down[name] = down
	end
end)

core.register_on_leaveplayer(function(player)
	local name = player:get_player_name()
	api.stop_drag(player)
	pending[name], was_down[name] = nil, nil
end)
