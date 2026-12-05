-- Player Voxelibre Physics API - physics for ANY entity (animals, mobs, items...)
--
--   local pb = api.ragdoll_object(mob)            -- the mob becomes a tumbling physics body
--   pb:attach_part("top", {rope = rope, index = 3}) -- ... optionally hang it on a rope
--   pb:release()                                 -- AI back on, mob stands where it ended up
--
--   local h = api.attach_object(mob, rope, 4.5)   -- kinematic: the mob rides the rope point
--   h:release()
--
-- While an entity is under our control its own on_step (AI) is switched off by overriding
-- the luaentity instance; releasing removes the override again.

local U, W, Sim, Rig, api = ...

local PB = {}
PB.__index = PB

local bodies = {}   -- list of active prop bodies
local riders = {}   -- list of kinematic rope riders

local function valid(o) return o ~= nil and o:get_pos() ~= nil end

-- ---------------------------------------------------------------- AI freeze --

local FROZEN = {}   -- luaentity -> saved state

function api.freeze_object(obj)
	local le = obj:get_luaentity()
	if not le or FROZEN[le] then return FROZEN[le] ~= nil end
	local props = obj:get_properties()
	FROZEN[le] = {
		physical = props.physical,
		on_step = rawget(le, "on_step"),
	}
	le.on_step = function() end
	obj:set_properties({physical = false})
	obj:set_velocity({x = 0, y = 0, z = 0})
	obj:set_acceleration({x = 0, y = 0, z = 0})
	return true
end

function api.unfreeze_object(obj)
	local le = obj:get_luaentity()
	local st = le and FROZEN[le]
	if not st then return false end
	le.on_step = st.on_step           -- nil -> falls back to the entity definition
	FROZEN[le] = nil
	if valid(obj) then obj:set_properties({physical = st.physical ~= false}) end
	return true
end

function api.is_object_frozen(obj)
	local le = obj:get_luaentity()
	return le ~= nil and FROZEN[le] ~= nil
end

-- ------------------------------------------------------------- prop bodies --

local SLOTS = {top = "U1", bottom = "U2", front = "F1", back = "F2", right = "R1", left = "R2"}
api.prop_slots = {"top", "bottom", "front", "back", "right", "left"}

-- opts: duration (s), velocity, impulse, hit_force (punch knockback multiplier, default 1),
--       on_release = function(body, reason)
function api.ragdoll_object(obj, opts)
	opts = opts or {}
	if obj.is_player and obj:is_player() then return api.start_ragdoll(obj, opts) end
	local le = obj:get_luaentity()
	if not le then return nil, "not an entity" end
	local existing = api.get_object_body(obj)
	if existing then return existing end
	if obj:get_attach() then return nil, "object is attached" end

	local props = obj:get_properties()
	local cb = props.collisionbox or {-0.3, 0, -0.3, 0.3, 1.7, 0.3}
	local sx, sy, sz = cb[4] - cb[1], cb[5] - cb[2], cb[6] - cb[3]
	local rad = U.clamp(math.min(sx, sy, sz) * 0.3, 0.1, 0.3)
	local a = math.max(0.05, sz / 2 - rad)
	local b = math.max(0.05, sy / 2 - rad)
	local c = math.max(0.05, sx / 2 - rad)
	local cyl = (cb[2] + cb[5]) / 2                -- centre height above the entity origin

	-- start from the entity's current orientation
	local rot = obj:get_rotation() or {x = 0, y = obj:get_yaw() or 0, z = 0}
	local rx, ry, rz, ux, uy, uz, fx, fy, fz = U.basis_from_euler(rot.x, rot.y, rot.z)
	local p = obj:get_pos()
	local cx, cy, cz = p.x + ux * cyl, p.y + uy * cyl, p.z + uz * cyl

	local sys = Sim.new({
		gravity = U.setting_number("gravity", tonumber(core.settings:get("movement_gravity")) or 9.81),
		iterations = 6,
		friction = U.setting_number("friction", 7),
		restitution = U.setting_number("bounce", 0.15),
		air_drag = U.setting_number("air_drag", 0.12),
	})
	local idx = {}
	local function add(name, x, y, z) idx[name] = sys:add_particle(x, y, z, rad, 1) end
	add("F1", cx + fx * a, cy + fy * a, cz + fz * a)
	add("F2", cx - fx * a, cy - fy * a, cz - fz * a)
	add("U1", cx + ux * b, cy + uy * b, cz + uz * b)
	add("U2", cx - ux * b, cy - uy * b, cz - uz * b)
	add("R1", cx + rx * c, cy + ry * c, cz + rz * c)
	add("R2", cx - rx * c, cy - ry * c, cz - rz * c)
	local names = {"F1", "F2", "U1", "U2", "R1", "R2"}
	for i = 1, #names do
		for j = i + 1, #names do sys:add_distance(idx[names[i]], idx[names[j]]) end
	end

	local pb = setmetatable({
		sys = sys, idx = idx, obj = obj, le = le, cyl = cyl,
		attachments = {}, removed = false, age = 0, lifetime = opts.duration,
		rot0 = rot, on_release = opts.on_release, hit_force = opts.hit_force or 1,
		data = opts.data or {},
	}, PB)
	local v = opts.velocity or obj:get_velocity() or {x = 0, y = 0, z = 0}
	for _, i in pairs(idx) do sys:set_velocity(i, v.x, v.y, v.z) end
	if opts.impulse then for _, i in pairs(idx) do sys:add_velocity(i, opts.impulse.x, opts.impulse.y, opts.impulse.z) end end

	-- yaw of the forward axis at start, to restore a sensible heading on release
	pb.yaw0 = U.atan2(-fx, fz)

	api.freeze_object(obj)
	-- knockback from punches: keep the mob's own damage handling, add a physical shove
	local def = core.registered_entities[le.name or ""] or {}
	le.on_punch = function(self, puncher, tflp, caps, dir, dmg)
		local d = dir or {x = 0, y = 0, z = 0}
		local f = (4 + ((caps and caps.damage_groups and caps.damage_groups.fleshy) or 1) * 0.8) * pb.hit_force
		for _, i in pairs(pb.idx) do pb.sys:add_velocity(i, d.x * f, d.y * f + 1.5, d.z * f) end
		if def.on_punch then return def.on_punch(self, puncher, tflp, caps, dir, dmg) end
	end

	bodies[#bodies + 1] = pb
	api.register_body(pb)
	pb:update_object()
	return pb
end

-- the body that currently controls `obj` (or nil)
function api.get_object_body(obj)
	for _, pb in ipairs(bodies) do
		if pb.obj == obj and not pb.removed then return pb end
	end
end

local function frame(pb)
	local s, I = pb.sys, pb.idx
	local fx, fy, fz = U.normalize(s.X[I.F1] - s.X[I.F2], s.Y[I.F1] - s.Y[I.F2], s.Z[I.F1] - s.Z[I.F2])
	local vx, vy, vz = s.X[I.U1] - s.X[I.U2], s.Y[I.U1] - s.Y[I.U2], s.Z[I.U1] - s.Z[I.U2]
	local d = vx * fx + vy * fy + vz * fz
	local ux, uy, uz = U.normalize(vx - fx * d, vy - fy * d, vz - fz * d)
	local rx, ry, rz = U.cross(ux, uy, uz, fx, fy, fz)
	return rx, ry, rz, ux, uy, uz, fx, fy, fz
end

function PB:get_pos()
	local s, I = self.sys, self.idx
	return {
		x = (s.X[I.F1] + s.X[I.F2] + s.X[I.U1] + s.X[I.U2]) / 4,
		y = (s.Y[I.F1] + s.Y[I.F2] + s.Y[I.U1] + s.Y[I.U2]) / 4,
		z = (s.Z[I.F1] + s.Z[I.F2] + s.Z[I.U1] + s.Z[I.U2]) / 4,
	}
end

function PB:get_velocity()
	local vx, vy, vz = self.sys:get_velocity(self.idx.F1)
	return {x = vx, y = vy, z = vz}
end

function PB:apply_impulse(vec)
	for _, i in pairs(self.idx) do self.sys:add_velocity(i, vec.x, vec.y, vec.z) end
end

function PB:is_asleep() return self.sys.asleep end
function PB:wake() self.sys:wake() end
function PB:get_speed() return self.sys:max_speed() end

function PB:update_object()
	local obj = self.obj
	if not valid(obj) then return end
	local rx, ry, rz, ux, uy, uz, fx, fy, fz = frame(self)
	local c = self:get_pos()
	local pos = {x = c.x - ux * self.cyl, y = c.y - uy * self.cyl, z = c.z - uz * self.cyl}
	local p, y, r = U.euler_from_basis(rx, ry, rz, ux, uy, uz, fx, fy, fz)
	local sgn = api._euler_sign or 1
	obj:set_pos(pos)
	obj:set_rotation({x = p * sgn, y = y * sgn, z = r * sgn})
end

api._attach.install(PB, {
	slot_end = function(self, slot) return self.idx[SLOTS[slot] or ""] end,
})

function PB:pre(dt)
	if self.removed then return false end
	self.age = self.age + dt
	if not valid(self.obj) then
		self:release("object_gone")
		return false
	end
	if self.lifetime and self.age >= self.lifetime then
		self:release("timeout")
		return false
	end
	self:update_attachments(dt)
	return not self.removed
end

function PB:post(dt, stepped)
	if self.removed then return end
	if stepped then self:update_object() end
end

-- Give the entity back: AI on, standing upright where it ended up.
function PB:release(reason)
	if self.removed then return end
	self:detach_all("released")
	self.removed = true
	api.unregister_body(self)
	for i, b in ipairs(bodies) do
		if b == self then table.remove(bodies, i) break end
	end
	local obj = self.obj
	if valid(obj) then
		local c = self:get_pos()
		local _, _, _, _, _, _, fx, _, fz = frame(self)
		local dyaw = 0
		if fx * fx + fz * fz > 0.04 then dyaw = U.atan2(-fx, fz) - self.yaw0 end
		self.le.on_punch = nil
		api.unfreeze_object(obj)
		obj:set_pos({x = c.x, y = c.y - self.cyl, z = c.z})
		local r0 = self.rot0
		obj:set_rotation({x = r0.x, y = r0.y + dyaw, z = r0.z})
		obj:set_velocity({x = 0, y = 0, z = 0})
	end
	if self.on_release then self.on_release(self, reason or "released") end
end
PB.remove = PB.release

-- -------------------------------------------------------- kinematic riders ---
-- The object simply rides a rope point (no swinging of its own).
function api.attach_object(obj, rope, index, opts)
	opts = opts or {}
	if obj.is_player and obj:is_player() then return nil, "use api.hang_on_rope for players" end
	if not obj:get_luaentity() then return nil, "not an entity" end
	api.freeze_object(obj)
	local h = {obj = obj, rope = rope, index = index or 1, offset = opts.offset or {x = 0, y = -0.6, z = 0},
		on_release = opts.on_release}
	function h:set_index(i) self.index = math.max(1, math.min(self.rope.n + 1, i)) end
	function h:release(reason)
		if self.dead then return end
		self.dead = true
		for i, r in ipairs(riders) do if r == self then table.remove(riders, i) break end end
		if valid(self.obj) then api.unfreeze_object(self.obj) end
		if self.on_release then self.on_release(self, reason or "released") end
	end
	riders[#riders + 1] = h
	return h
end

core.register_globalstep(function(dt)
	for i = #riders, 1, -1 do
		local h = riders[i]
		if h and not h.dead then
			if h.rope.removed or not valid(h.obj) then
				h:release("target_lost")
			else
				local p = h.rope:get_point(h.index)
				h.obj:set_pos({x = p.x + h.offset.x, y = p.y + h.offset.y, z = p.z + h.offset.z})
				h.obj:set_velocity({x = 0, y = 0, z = 0})
			end
		end
	end
end)

core.register_on_shutdown(function()
	for i = #bodies, 1, -1 do bodies[i]:release("shutdown") end
	for i = #riders, 1, -1 do riders[i]:release("shutdown") end
end)
