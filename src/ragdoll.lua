-- Player Voxelibre Physics API - ragdoll manager (players, clones, free dummies)

local U, W, Sim, Rig, E, api = ...

local R = {}
R.__index = R

local active = {}        -- id -> ragdoll
local by_player = {}     -- name -> ragdoll that *is* the player
local clones = {}        -- owner name -> list of ragdolls
local next_id = 0

-- Locks: a locked player can't get up (no /ragdoll, no timeout, no get-up key) until unlocked.
-- Persisted in mod storage, re-applied after rejoin / respawn.
local lock_store = core.get_mod_storage()
local locks = {}      -- name -> name of whoever locked them
do
	local s = lock_store:get_string("locks")
	if s ~= "" then locks = core.deserialize(s) or {} end
end
local function save_locks() lock_store:set_string("locks", core.serialize(locks)) end

api.registered_on_start = {}
api.registered_on_stop = {}
api.registered_on_punch = {}
api.registered_on_impact = {}
api.registered_can_ragdoll = {}

local function to_player(p)
	if type(p) == "string" then return core.get_player_by_name(p) end
	if p and p.is_player and p:is_player() then return p end
end

local function player_name(p)
	if type(p) == "string" then return p end
	return p and p.get_player_name and p:get_player_name()
end

local function valid(obj)
	return obj ~= nil and obj:get_pos() ~= nil
end

local function euler_sign() return api._euler_sign or 1 end

-- skin + armor texture pair for the ragdoll meshes (real ones, even if hidden)
function api.get_player_textures(player)
	local t = api.get_real_textures(player) or {}
	return {t[1] or "pvp_blank.png", t[2] or "pvp_blank.png"}
end

local function system_options()
	return {
		gravity = U.setting_number("gravity", tonumber(core.settings:get("movement_gravity")) or 9.81),
		iterations = math.floor(U.setting_number("iterations", 8)),
		friction = U.setting_number("friction", 7),
		restitution = U.setting_number("bounce", 0.15),
		air_drag = U.setting_number("air_drag", 0.12),
		allow_sleep = U.setting_bool("sleep", true),
	}
end

-- ---------------------------------------------------------------- creation --

-- def: pos (feet), yaw, velocity, topple, textures ({skin, armor}), owner, kind,
--      lifetime, impulse, on_punch, on_rightclick, on_remove, data
function api.spawn_ragdoll(def)
	local pos = def.pos
	assert(pos, "spawn_ragdoll: pos required")
	next_id = next_id + 1
	local sys = Sim.new(system_options())
	local yaw = def.yaw or 0
	local rig = Rig.new(sys, pos.x, pos.y, pos.z, yaw)
	local v = def.velocity or {x = 0, y = 0, z = 0}
	rig:launch(v.x, v.y, v.z, yaw, def.topple or 0)
	if def.impulse then rig:impulse(nil, def.impulse.x, def.impulse.y, def.impulse.z) end

	local rd = setmetatable({
		id = next_id,
		sys = sys,
		rig = rig,
		owner = def.owner,
		kind = def.kind or "dummy",
		textures = def.textures or {"pvp_blank.png", "pvp_blank.png"},
		objs = {},
		age = 0,
		lifetime = def.lifetime,
		probe_t = 0,
		dmg_cd = 0.5,
		removed = false,
		frozen = false,
		on_punch = def.on_punch,
		on_rightclick = def.on_rightclick,
		on_remove = def.on_remove,
		data = def.data or {},
	}, R)
	rd.attachments = {}
	active[rd.id] = rd
	api.register_body(rd)
	for _, part in ipairs(Rig.PARTS) do rd:spawn_part(part) end
	rd:update_entities()
	return rd
end

function R:spawn_part(part)
	local tr = self.cached_tr and self.cached_tr[part] or (self.rig:transforms())[part]
	local obj = core.add_entity({x = tr[1], y = tr[2], z = tr[3]}, E.part_entity_name(part))
	if not obj then return end
	obj:set_properties({textures = self.textures})
	local le = obj:get_luaentity()
	if le then le._rd = self end
	self.objs[part] = obj
end

-- ----------------------------------------------------------------- queries --

function R:get_pos()
	local x, y, z = self.rig:pelvis_pos()
	return {x = x, y = y, z = z}
end

function R:get_part_pos(part)
	local tr = self.rig:transforms()[part]
	if tr then return {x = tr[1], y = tr[2], z = tr[3]} end
end

-- {pos = vec, rotation = {x=pitch,y=yaw,z=roll}} exactly as sent to the entity
function R:get_part_transform(part)
	local t = self.rig:transforms()[part]
	if t then
		return {pos = {x = t[1], y = t[2], z = t[3]}, rotation = {x = t[4], y = t[5], z = t[6]}}
	end
end

function R:get_part_velocity(part)
	local name = Rig.PART_END[part]
	if not name then return end
	local vx, vy, vz = self.sys:get_velocity(self.rig.idx[name])
	return {x = vx, y = vy, z = vz}
end

function R:get_velocity()
	local vx, vy, vz = self.sys:get_velocity(self.rig.idx.P)
	return {x = vx, y = vy, z = vz}
end

function R:get_speed()
	return self.sys:max_speed()
end

function R:is_asleep() return self.sys.asleep end
function R:wake() self.sys:wake() end
function R:get_owner() return self.owner and core.get_player_by_name(self.owner) end

-- is any part of the body touching the ground right now?
function R:is_grounded()
	for i = 1, self.sys.n do if self.sys.GROUND[i] then return true end end
	return false
end

-- --------------------------------------------------------------- mutation --

function R:apply_impulse(vec, part)
	self.rig:impulse(part, vec.x, vec.y, vec.z)
end

function R:set_velocity(vec)
	for _, i in pairs(self.rig.idx) do self.sys:set_velocity(i, vec.x, vec.y, vec.z) end
end

function R:teleport(pos)
	local c = self:get_pos()
	local dx, dy, dz = pos.x - c.x, pos.y - c.y, pos.z - c.z
	for _, i in pairs(self.rig.idx) do
		local x, y, z = self.sys:get_pos(i)
		self.sys:set_pos(i, x + dx, y + dy, z + dz, true)
	end
	self.sys:wake()
end

-- Pull the free end of a part (hand / foot / head top / pelvis) towards `pos`
-- every physics step. strength 0..1. Used for grabbing and carrying.
function R:pull_part(part, pos, strength)
	local name = Rig.PART_END[part]
	if not name then return false end
	self.sys:pull(self.rig.idx[name], pos.x, pos.y, pos.z, strength or 0.3)
	return true
end

function R:release_part(part)
	local name = Rig.PART_END[part]
	if name then self.sys:release(self.rig.idx[name]) end
end

function R:release_all()
	for part in pairs(Rig.PART_END) do self:release_part(part) end
end

-- Freeze the body in place (stops simulating, keeps entities). Unfreeze to continue.
function R:freeze(state)
	self.frozen = state ~= false
	if not self.frozen then self.sys:wake() end
end

function R:set_textures(tex)
	self.textures = {tex[1] or "pvp_blank.png", tex[2] or "pvp_blank.png"}
	for _, obj in pairs(self.objs) do
		if valid(obj) then obj:set_properties({textures = self.textures}) end
	end
end

-- ------------------------------------------------------------ entity sync --

function R:update_entities()
	local tr = self.rig:transforms()
	self.cached_tr = tr
	local sgn = euler_sign()
	for _, part in ipairs(Rig.PARTS) do
		local obj = self.objs[part]
		if not valid(obj) then
			self.objs[part] = nil
			self:spawn_part(part)
			obj = self.objs[part]
		end
		if obj then
			local t = tr[part]
			obj:set_pos({x = t[1], y = t[2], z = t[3]})
			obj:set_rotation({x = t[4] * sgn, y = t[5] * sgn, z = t[6] * sgn})
		end
	end
end

-- Attachments (rd:attach_part & friends) come from the shared mixin in attach.lua
api._attach.install(R, {
	slot_end = function(self, part)
		local name = Rig.PART_END[part]
		return name and self.rig.idx[name]
	end,
	slot_joint = function(self, part)
		local name = Rig.PART_JOINT[part]
		return name and self.rig.idx[name]
	end,
})

-- ------------------------------------------------------------ interaction --

function R:handle_rightclick(part, clicker)
	if self.on_rightclick then self.on_rightclick(self, part, clicker) end
end

local function puncher_is_ragdoll(puncher)
	return U.setting_bool("block_interaction", true) and puncher and puncher.is_player
		and puncher:is_player() and by_player[puncher:get_player_name()] ~= nil
end

function R:handle_punch(part, puncher, tflp, caps, dir)
	if puncher_is_ragdoll(puncher) then return end
	for _, f in ipairs(api.registered_on_punch) do
		if f(self, part, puncher, tflp, caps, dir) == true then return end
	end
	if self.on_punch and self.on_punch(self, part, puncher, tflp, caps, dir) == true then return end

	local dmg = 1
	if caps and caps.damage_groups then
		dmg = caps.damage_groups.fleshy or 1
		if not caps.damage_groups.fleshy then
			for _, v in pairs(caps.damage_groups) do dmg = math.max(dmg, v) end
		end
	end
	local full = (caps and caps.full_punch_interval) or 1
	local ratio = U.clamp((tflp or full) / full, 0.2, 1)

	if not dir and puncher and puncher.get_pos then
		local a, b = puncher:get_pos(), self:get_pos()
		local nx, ny, nz = U.normalize(b.x - a.x, b.y - a.y, b.z - a.z)
		dir = {x = nx, y = ny, z = nz}
	end
	dir = dir or {x = 0, y = 0, z = 0}

	local strength = (3 + dmg * 1.2) * ratio * U.setting_number("punch_force", 1)
	self.rig:impulse(part, dir.x * strength, dir.y * strength + 1.5 * ratio, dir.z * strength)

	local owner = self:get_owner()
	if owner and self.kind == "player" and puncher ~= owner and puncher then
		owner:punch(puncher, tflp or full, caps, dir)
	end
end

-- ------------------------------------------------------------------ step ----

local function fall_damage(rd, dt)
	local sys = rd.sys
	local impact = sys.impact
	sys.impact = 0
	rd.dmg_cd = rd.dmg_cd - dt
	if impact <= 0 then return end
	for _, f in ipairs(api.registered_on_impact) do f(rd, impact, sys.impact_index) end
	if rd.kind ~= "player" or not U.setting_bool("fall_damage", true) then return end
	if rd.dmg_cd > 0 then return end
	local player = rd:get_owner()
	if not player then return end
	local h = impact * impact / (2 * sys.gravity)
	local dmg = (h - 3) * U.setting_number("fall_damage_scale", 1)
	dmg = math.min(dmg, 40)
	if dmg >= 1 then
		rd.dmg_cd = 0.6
		player:set_hp(math.max(0, player:get_hp() - math.floor(dmg + 0.5)), {type = "fall", from = "mod"})
	end
end

local GETUP_KEY = {jump = "jump", sneak = "sneak"}

function R:pre(dt)
	if self.removed then return false end
	self.age = self.age + dt

	if self.lifetime and self.age >= self.lifetime and not self.locked then
		self:remove("timeout")
		return false
	end

	if self.kind == "player" then
		local player = self:get_owner()
		if not player then
			self:remove("left")
			return false
		end
		-- optional: hold a key to get up
		local key = GETUP_KEY[core.settings:get("player_voxelibre_physics_api.getup_key") or "none"]
		if key and not self.locked then
			if player:get_player_control()[key] then
				self._getup_t = (self._getup_t or 0) + dt
				if self._getup_t > 0.7 then
					self:remove("getup")
					return false
				end
			else
				self._getup_t = 0
			end
		end
		-- keep the body textures in sync with skin/armor changes
		self._tex_t = (self._tex_t or 0) + dt
		if self._tex_t > 0.5 then
			self._tex_t = 0
			local t = api.get_player_textures(player)
			if t[1] ~= self.textures[1] or t[2] ~= self.textures[2] then self:set_textures(t) end
		end
	end

	self:update_attachments(dt)
	if self.removed then return false end
	return not self.frozen
end

function R:post(dt, stepped)
	if self.removed then return end
	if stepped then
		fall_damage(self, dt)
		self:update_entities()
	end
	if self.kind == "player" then self:update_camera() end
end

-- ------------------------------------------------------- player ragdolling --

function R:update_camera()
	local anchor = self.anchor
	if not valid(anchor) then return end
	local x, y, z = self.rig:head_camera_pos()
	anchor:set_pos({x = x, y = y, z = z})
end

-- find a spot where the (standing) player fits, near the ragdoll pelvis
local function find_standing_pos(p)
	local x, z = p.x, p.z
	for dy = -0.8, 2.5, 0.1 do
		local y = p.y + dy
		if not W.aabb_blocked(x - 0.29, y + 0.01, z - 0.29, x + 0.29, y + 1.75, z + 0.29) then
			return {x = x, y = y, z = z}
		end
	end
	return {x = x, y = p.y + 1, z = z}
end

-- Veto hook: function(player, opts) -> false or "reason" to refuse
function api.register_can_ragdoll(f) table.insert(api.registered_can_ragdoll, f) end

function api.start_ragdoll(player_or_name, opts)
	opts = opts or {}
	local player = to_player(player_or_name)
	if not player then return nil, "no such player" end
	local name = player:get_player_name()
	if by_player[name] then return by_player[name] end
	if player:get_hp() <= 0 then return nil, "player is dead" end
	for _, f in ipairs(api.registered_can_ragdoll) do
		local ok = f(player, opts)
		if ok == false or type(ok) == "string" then
			return nil, type(ok) == "string" and ok or "refused"
		end
	end
	if player:get_attach() then
		if opts.force then player:set_detach() else return nil, "player is attached to something" end
	end

	W.clear_cache()
	local props = player:get_properties()
	local eye_height = props.eye_height or 1.625
	local textures = api.get_player_textures(player)   -- read BEFORE hiding
	local pos = player:get_pos()
	local yaw = player:get_look_horizontal() or 0
	local vel = opts.velocity or player:get_velocity() or {x = 0, y = 0, z = 0}
	local topple = opts.topple
	if topple == nil then topple = U.setting_number("topple_speed", 2.0) end

	local rd = api.spawn_ragdoll({
		pos = pos, yaw = yaw, velocity = vel, topple = topple, impulse = opts.impulse,
		textures = textures,
		owner = name, kind = "player", lifetime = opts.duration,
		on_punch = opts.on_punch, on_rightclick = opts.on_rightclick, data = opts.data,
	})
	rd.on_stop = opts.on_stop
	by_player[name] = rd
	if locks[name] then
		rd.locked = true
		rd.lifetime = nil
	end

	api.hide_player(player, "ragdoll")

	local cx, cy, cz = rd.rig:head_camera_pos()
	local anchor = core.add_entity({x = cx, y = cy, z = cz}, E.anchor_name)
	if anchor then
		local le = anchor:get_luaentity()
		if le then le._rd = rd end
		rd.anchor = anchor
		player:set_attach(anchor, "", {x = 0, y = -eye_height * 10, z = 0}, {x = 0, y = 0, z = 0})
	end
	for _, f in ipairs(api.registered_on_start) do f(player, rd) end
	return rd
end

-- Get a player back up. Refused (returns false, "locked") while the player is locked,
-- unless `force` is true or the reason is death / left / shutdown.
function api.stop_ragdoll(player_or_name, reason, force)
	local name = player_name(player_or_name)
	local rd = name and by_player[name]
	if not rd then return false end
	if rd.locked and not force and reason ~= "death" and reason ~= "left" and reason ~= "shutdown" then
		return false, "locked"
	end
	rd:remove(reason or "stopped")
	return true
end

-- Lock: turn the player into a ragdoll (if needed) and keep them there until unlocked.
-- `by` = name of whoever did it (they may unlock again, and so may admins).
function api.lock_ragdoll(player_or_name, by)
	local name = player_name(player_or_name)
	if not name then return false end
	locks[name] = by or name
	save_locks()
	local player = core.get_player_by_name(name)
	if player then
		local rd = api.get_ragdoll(player) or api.start_ragdoll(player, {force = true})
		if rd then
			rd.locked = true
			rd.lifetime = nil
		end
	end
	return true
end

function api.unlock_ragdoll(player_or_name)
	local name = player_name(player_or_name)
	if not name or not locks[name] then return false end
	locks[name] = nil
	save_locks()
	local rd = by_player[name]
	if rd then rd.locked = nil end
	return true
end

-- returns the name of whoever locked the player (or nil)
function api.is_ragdoll_locked(player_or_name)
	local name = player_name(player_or_name)
	return name and locks[name] or nil
end

function api.get_locked_players()
	local out = {}
	for n, by in pairs(locks) do out[n] = by end
	return out
end

function api.toggle_ragdoll(player_or_name, opts)
	local player = to_player(player_or_name)
	if not player then return nil end
	if by_player[player:get_player_name()] then
		local ok, err = api.stop_ragdoll(player)
		if not ok then return nil, err end
		return false
	end
	local rd, err = api.start_ragdoll(player, opts)
	return rd ~= nil, err
end

function api.is_ragdoll(player_or_name)
	local name = player_name(player_or_name)
	return name ~= nil and by_player[name] ~= nil
end

function api.get_ragdoll(player_or_name)
	local name = player_name(player_or_name)
	return name and by_player[name] or nil
end

-- --------------------------------------------------------------- removal ----

function R:remove(reason)
	if self.removed then return end
	self:detach_all("removed")
	self.removed = true
	active[self.id] = nil
	api.unregister_body(self)

	if self.kind == "player" and self.owner then
		by_player[self.owner] = nil
		local player = core.get_player_by_name(self.owner)
		if player then
			player:set_detach()
			api.show_player(player, "ragdoll")
			W.clear_cache()
			local x, y, z = self.rig:pelvis_pos()
			player:set_pos(find_standing_pos({x = x, y = y, z = z}))
			local v = player:get_velocity()
			if v then player:add_velocity({x = -v.x, y = -v.y, z = -v.z}) end
		end
	elseif self.kind == "clone" and self.owner and clones[self.owner] then
		for i, c in ipairs(clones[self.owner]) do
			if c == self then table.remove(clones[self.owner], i) break end
		end
	end

	for _, obj in pairs(self.objs) do
		if valid(obj) then obj:remove() end
	end
	self.objs = {}
	if valid(self.anchor) then self.anchor:remove() end
	self.anchor = nil

	if self.on_stop then self.on_stop(self, reason) end
	if self.on_remove then self.on_remove(self, reason) end
	local player = self.owner and core.get_player_by_name(self.owner)
	for _, f in ipairs(api.registered_on_stop) do f(player, self, reason) end
end

-- ----------------------------------------------------------------- clones ---

function api.spawn_clone(player_or_name, opts)
	opts = opts or {}
	local player = to_player(player_or_name)
	if not player then return nil, "no such player" end
	local name = player:get_player_name()
	clones[name] = clones[name] or {}
	local max = math.floor(U.setting_number("max_clones", 5))
	while #clones[name] >= max do clones[name][1]:remove("replaced") end

	W.clear_cache()
	local yaw = player:get_look_horizontal() or 0
	local dx, dz = U.yaw_to_dir(yaw)
	local p = player:get_pos()
	local pos = opts.pos or {x = p.x + dx * 1.4, y = p.y, z = p.z + dz * 1.4}
	local topple = opts.topple
	if topple == nil then topple = U.setting_number("topple_speed", 2.0) end
	local life = opts.lifetime
	if life == nil and U.setting_number("clone_lifetime", 0) > 0 then
		life = U.setting_number("clone_lifetime", 0)
	end
	local rd = api.spawn_ragdoll({
		pos = pos, yaw = opts.yaw or yaw, velocity = opts.velocity, topple = topple,
		impulse = opts.impulse, textures = api.get_player_textures(player),
		owner = name, kind = "clone", lifetime = life,
		on_punch = opts.on_punch, on_rightclick = opts.on_rightclick, data = opts.data,
	})
	table.insert(clones[name], rd)
	return rd
end

function api.get_clones(player_or_name)
	local name = player_name(player_or_name)
	local list = {}
	for _, c in ipairs(clones[name or ""] or {}) do list[#list + 1] = c end
	return list
end

function api.remove_clones(player_or_name)
	local list = api.get_clones(player_or_name)
	for _, c in ipairs(list) do c:remove("removed") end
	return #list
end

function api.get_all_ragdolls()
	local list = {}
	for _, rd in pairs(active) do list[#list + 1] = rd end
	return list
end

-- all ragdolls whose pelvis is within `radius` of `pos`
function api.get_ragdolls_near(pos, radius)
	local list = {}
	for _, rd in pairs(active) do
		local p = rd:get_pos()
		if vector.distance(p, pos) <= radius then list[#list + 1] = rd end
	end
	return list
end

-- Blast: ragdolls every player in `radius` (unless opts.players == false), shoves every
-- existing ragdoll too. Linear falloff. opts: duration (default 6), topple, upward (default 5),
-- ragdolls = false to skip existing bodies. Returns number of affected bodies.
function api.explode(center, radius, power, opts)
	opts = opts or {}
	local n = 0
	local function impulse_for(p)
		local dx, dy, dz = p.x - center.x, p.y - center.y + 0.5, p.z - center.z
		local dist = U.length(dx, dy, dz)
		if dist >= radius then return nil end
		local f = power * (1 - dist / radius) + 2
		local nx, ny, nz = U.normalize(dx, dy, dz)
		if dist < 0.1 then nx, ny, nz = 0, 1, 0 end
		return {x = nx * f, y = ny * f + (opts.upward or 5), z = nz * f}
	end
	if opts.players ~= false then
		for _, pl in ipairs(core.get_connected_players()) do
			local imp = impulse_for(pl:get_pos())
			if imp then
				local rd = api.get_ragdoll(pl)
				if rd then
					rd:apply_impulse(imp)
					n = n + 1
				elseif api.start_ragdoll(pl, {impulse = imp, duration = opts.duration or 6,
						topple = opts.topple or 0}) then
					n = n + 1
				end
			end
		end
	end
	if opts.ragdolls ~= false then
		for _, rd in ipairs(api.get_all_ragdolls()) do
			if rd.kind ~= "player" then
				local imp = impulse_for(rd:get_pos())
				if imp then rd:apply_impulse(imp) n = n + 1 end
			end
		end
	end
	return n
end

-- ------------------------------------------------------------- registration --

function api.register_on_ragdoll_start(f) table.insert(api.registered_on_start, f) end
function api.register_on_ragdoll_stop(f) table.insert(api.registered_on_stop, f) end
function api.register_on_ragdoll_punch(f) table.insert(api.registered_on_punch, f) end
function api.register_on_ragdoll_impact(f) table.insert(api.registered_on_impact, f) end

-- ------------------------------------------------------------ engine hooks --

-- stop *before* a lethal hit lands, so death/drops happen where the body is
core.register_on_player_hpchange(function(player, change)
	local rd = by_player[player:get_player_name()]
	if rd and change < 0 and player:get_hp() + change <= 0 then
		rd:remove("death")
	end
	return change
end, true)

core.register_on_dieplayer(function(player)
	api.stop_ragdoll(player, "death")
end)

core.register_on_leaveplayer(function(player)
	local name = player:get_player_name()
	api.stop_ragdoll(player, "left")
	if U.setting_bool("remove_clones_on_leave", true) then api.remove_clones(name) end
end)

core.register_on_shutdown(function()
	for _, rd in ipairs(api.get_all_ragdolls()) do rd:remove("shutdown") end
end)

-- A ragdolled player can't dig/place/punch (setting block_interaction, default on)
core.register_on_punchplayer(function(player, hitter)
	if hitter and hitter.is_player and hitter:is_player() and U.setting_bool("block_interaction", true)
			and by_player[hitter:get_player_name()] then
		return true
	end
end)

core.register_on_mods_loaded(function()
	local old = core.is_protected
	core.is_protected = function(pos, name)
		if by_player[name] and U.setting_bool("block_interaction", true) then return true end
		return old(pos, name)
	end
end)

-- locked players are put back into their ragdoll after rejoining / respawning
local function relock(player)
	local name = player:get_player_name()
	if not locks[name] then return end
	core.after(1, function()
		local p = core.get_player_by_name(name)
		if p and locks[name] and not api.is_ragdoll(p) and p:get_hp() > 0 then
			api.start_ragdoll(p, {force = true})
		end
	end)
end
core.register_on_joinplayer(relock)
core.register_on_respawnplayer(function(player) relock(player) end)
