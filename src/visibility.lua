-- Player Voxelibre Physics API - robust player hiding.
--
-- `is_visible = false` alone is NOT enough for player models (other mods keep
-- re-applying textures / sizes). So we combine several methods and re-check
-- every server step, remembering the "real" values so show_player() restores
-- exactly what the player had (including a skin/armor changed meanwhile).

local U, api = ...
local BLANK = "pvp_blank.png"
local ZERO_BOX = {0, 0, 0, 0, 0, 0}

local state = {}   -- name -> {reasons = {}, saved = {}, children = {}}

local function copy_list(t)
	local c = {}
	for i = 1, #t do c[i] = t[i] end
	return c
end

local function box_is_zero(b)
	if not b then return true end
	for i = 1, 6 do if b[i] ~= 0 then return false end end
	return true
end

local function textures_blank(t)
	for i = 1, #t do if t[i] ~= BLANK then return false end end
	return true
end

local function enforce(player, st)
	local props = player:get_properties()
	local sv, set = st.saved, {}

	local vs = props.visual_size
	if vs and (vs.x ~= 0 or vs.y ~= 0) then
		sv.visual_size = {x = vs.x, y = vs.y, z = vs.z or vs.x}
		set.visual_size = {x = 0, y = 0, z = 0}
	end

	local tex = props.textures
	if tex and #tex > 0 and not textures_blank(tex) then
		sv.textures = copy_list(tex)
		local blank = {}
		for i = 1, #tex do blank[i] = BLANK end
		set.textures = blank
	end

	if props.is_visible ~= false then
		sv.is_visible = props.is_visible
		set.is_visible = false
	end
	if props.pointable ~= false then
		sv.pointable = props.pointable
		set.pointable = false
	end
	if not box_is_zero(props.collisionbox) then
		sv.collisionbox = copy_list(props.collisionbox)
		set.collisionbox = ZERO_BOX
	end
	if not box_is_zero(props.selectionbox) then
		sv.selectionbox = copy_list(props.selectionbox)
		set.selectionbox = ZERO_BOX
	end
	local nc = props.nametag_color
	if not nc or (nc.a == nil or nc.a ~= 0) then
		sv.nametag_color = nc
		set.nametag_color = {a = 0, r = 0, g = 0, b = 0}
	end
	if props.show_on_minimap ~= false then
		sv.show_on_minimap = props.show_on_minimap
		set.show_on_minimap = false
	end
	if next(set) then player:set_properties(set) end

	-- wielditem / attached entities (wieldview, hats, ...)
	for _, c in ipairs(player:get_children()) do
		local cp = c:get_properties()
		if cp and cp.is_visible ~= false then
			st.children[#st.children + 1] = {obj = c}
			c:set_properties({is_visible = false})
		end
	end
end

local function restore(player, st)
	local sv = st.saved
	local set = {
		is_visible = sv.is_visible ~= false,
		pointable = sv.pointable ~= false,
		visual_size = sv.visual_size or {x = 1, y = 1, z = 1},
		show_on_minimap = sv.show_on_minimap ~= false,
		nametag_color = sv.nametag_color or {a = 255, r = 255, g = 255, b = 255},
	}
	if sv.collisionbox then set.collisionbox = sv.collisionbox end
	if sv.selectionbox then set.selectionbox = sv.selectionbox end
	if sv.textures then set.textures = sv.textures end
	player:set_properties(set)
	for _, c in ipairs(st.children) do
		if c.obj and c.obj:get_pos() then c.obj:set_properties({is_visible = true}) end
	end
end

-- Hide a player completely (model, armor, wielditem, nametag, hitbox).
-- `reason` lets several mods hide the same player; the player is shown again
-- when every reason has been released.
function api.hide_player(player, reason)
	if type(player) == "string" then player = core.get_player_by_name(player) end
	if not player then return false end
	local name = player:get_player_name()
	local st = state[name]
	if not st then
		st = {reasons = {}, saved = {}, children = {}}
		state[name] = st
	end
	st.reasons[reason or "api"] = true
	enforce(player, st)
	return true
end

function api.show_player(player, reason)
	if type(player) == "string" then player = core.get_player_by_name(player) end
	if not player then return false end
	local name = player:get_player_name()
	local st = state[name]
	if not st then return false end
	st.reasons[reason or "api"] = nil
	if next(st.reasons) == nil then
		state[name] = nil
		restore(player, st)
	end
	return true
end

function api.is_player_hidden(player)
	local name = type(player) == "string" and player or player:get_player_name()
	return state[name] ~= nil
end

-- Real (un-blanked) textures of a player, even while hidden.
function api.get_real_textures(player)
	local st = state[player:get_player_name()]
	if st and st.saved.textures then return st.saved.textures end
	return player:get_properties().textures
end

core.register_globalstep(function()
	for name, st in pairs(state) do
		local player = core.get_player_by_name(name)
		if player then enforce(player, st) else state[name] = nil end
	end
end)

core.register_on_leaveplayer(function(player) state[player:get_player_name()] = nil end)
core.register_on_joinplayer(function(player) state[player:get_player_name()] = nil end)
