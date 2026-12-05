-- Player Voxelibre Physics API - physics ropes (chains of cylinder segments).
--
--   local rope = api.create_rope({pos = anchor, segments = 8})
--
-- Ropes are real physics objects: they collide with nodes, swing, can be pushed,
-- punched and (through attachments) carry the weight of ragdoll bodies.

local U, W, Sim, Rig, api = ...

local RP = {}
RP.__index = RP

local ROPE_ENTITY = api.modname .. ":rope_segment"
api.rope_entity_name = ROPE_ENTITY
api.registered_rope_hooks = {}

local ropes = {}
local next_id = 0

local function valid(obj)
	return obj ~= nil and obj:get_pos() ~= nil
end

local MODEL_LEN = 0.5   -- length of the segment mesh in nodes

-- ----------------------------------------------------------------- styles ---
-- A style is {color = "red" | "#ff8800", visible = true|false, thickness = 1, glow = 0..14,
-- texture = "..."}. Everything is applied through entity properties, so EVERY player sees
-- the colour / the invisibility (an invisible rope is simply not drawn for anyone).

local COLORS = {
	red = "#e02020", green = "#20b020", blue = "#2040e0", yellow = "#f0d010", orange = "#f08010",
	purple = "#9020c0", pink = "#ff70b0", black = "#202020", white = "#ffffff", brown = "#80501c",
	cyan = "#10c8d8", gray = "#909090", grey = "#909090", lime = "#80e020", magenta = "#e020c0",
	gold = "#e0b020", silver = "#c0c0c8", teal = "#108080", navy = "#102070",
}

-- "red" / "#f80" / "#ff8800" -> "#rrggbb" (or nil)
function api.parse_color(c)
	if type(c) ~= "string" then return nil end
	c = c:lower():trim()
	if COLORS[c] then return COLORS[c] end
	local h = c:match("^#?(%x%x%x%x%x%x)$")
	if h then return "#" .. h end
	local s = c:match("^#?(%x%x%x)$")
	if s then return "#" .. s:gsub(".", function(ch) return ch .. ch end) end
	if core.colorspec_to_colorstring then
		local ok, cs = pcall(core.colorspec_to_colorstring, c)
		if ok and cs then return cs:sub(1, 7) end
	end
end
api.rope_colors = COLORS

local function style_props(style, L)
	style = style or {}
	local th = U.clamp(style.thickness or 1, 0.3, 4)
	local tex = style.texture or "pvp_rope.png"
	local col = style.color and api.parse_color(style.color)
	if col then tex = "pvp_rope_white.png^[multiply:" .. col end
	local visible = style.visible ~= false
	return {
		textures = {tex},
		visual_size = {x = th, y = L / 0.5, z = th},
		is_visible = visible,
		pointable = visible,
		glow = U.clamp(math.floor(style.glow or 0), 0, 14),
		selectionbox = {-0.1 * th, 0, -0.1 * th, 0.1 * th, L, 0.1 * th, rotate = true},
	}
end

-- per player default style (saved in player meta; used by ropes they create)
function api.get_player_rope_style(player)
	if type(player) == "string" then player = core.get_player_by_name(player) end
	if not player then return {} end
	local s = player:get_meta():get_string("pvp_rope_style")
	if s == "" then return {} end
	return core.parse_json(s) or {}
end

function api.set_player_rope_style(player, style)
	if type(player) == "string" then player = core.get_player_by_name(player) end
	if not player then return false end
	player:get_meta():set_string("pvp_rope_style", style and next(style) and core.write_json(style) or "")
	return true
end

-- def:
--   pos            anchor point of the first particle (required)
--   segments       number of segments (default 8)
--   segment_length (default 0.5)
--   direction      initial direction (default {0,-1,0}, hangs down)
--   end_pos        optional: anchor the far end too (bridge / clothesline). Segments are then
--                  computed from the distance and `slack` (default 1.04)
--   anchored       false = free rope (nothing pinned)
--   radius         collision radius (default 0.06)
--   style          {color=, visible=, thickness=, glow=, texture=} (see above)
--   owner          player name/ObjectRef: uses their saved style when `style` is not given
--   lifetime       seconds until it removes itself
--   on_punch(rope, seg, puncher, tflp, caps, dir)    return true to cancel default (a shove)
--   on_rightclick(rope, seg, clicker)
--   on_remove(rope, reason), data = {}
function api.create_rope(def)
	assert(def.pos, "create_rope: pos required")
	next_id = next_id + 1
	local L = def.segment_length or 0.5
	local n = def.segments or 8
	local dir = def.direction or {x = 0, y = -1, z = 0}
	local dx, dy, dz = U.normalize(dir.x, dir.y, dir.z)
	local p0 = def.pos

	if def.end_pos then
		local e = def.end_pos
		local dist = U.length(e.x - p0.x, e.y - p0.y, e.z - p0.z)
		n = math.max(1, math.ceil(dist / L))
		L = dist * (def.slack or 1.04) / n
		dx, dy, dz = U.normalize(e.x - p0.x, e.y - p0.y, e.z - p0.z)
	end

	local sys = Sim.new({
		iterations = def.iterations or 20,
		air_drag = def.air_drag or 0.5,
		friction = def.friction or 3,
		restitution = 0,
		ground_damp = 3,
		sleep_speed = 0.05,
		gravity = U.setting_number("gravity", tonumber(core.settings:get("movement_gravity")) or 9.81),
	})
	sys.probe_eps = 4e-4   -- long chains creep a little in a probe step; don't treat that as movement
	local rp = setmetatable({
		id = next_id, sys = sys, n = n, L = L,
		objs = {}, age = 0, removed = false, lifetime = def.lifetime,
		style = def.style or {},
		owner = type(def.owner) == "string" and def.owner or (def.owner and def.owner.get_player_name and def.owner:get_player_name()) or nil,
		follow = {},
		radius = def.radius or 0.06,
		on_punch = def.on_punch, on_rightclick = def.on_rightclick, on_remove = def.on_remove,
		data = def.data or {},
		base_iw = {}, holds = {},
		anchored = def.anchored ~= false,
		probe_t = 0,
	}, RP)

	for k = 0, n do
		local i = sys:add_particle(p0.x + dx * L * k, p0.y + dy * L * k, p0.z + dz * L * k, rp.radius, 1)
		rp.base_iw[i] = 1
		if i > 1 then sys:add_distance(i - 1, i, L) end
	end
	rp.anchor = {x = p0.x, y = p0.y, z = p0.z}
	if rp.anchored then rp:_pin(1, p0) end
	if def.end_pos then
		rp.end_anchor = {x = def.end_pos.x, y = def.end_pos.y, z = def.end_pos.z}
		rp:_pin(n + 1, def.end_pos)
	end

	if not def.style and rp.owner then rp.style = api.get_player_rope_style(rp.owner) end
	if def.texture and not rp.style.texture then rp.style.texture = def.texture end
	ropes[rp.id] = rp
	api.register_body(rp)
	for i = 1, n do rp:_spawn_segment(i) end
	rp:update_entities()
	for _, f in ipairs(api.registered_rope_hooks) do f(rp) end
	return rp
end

function RP:_pin(i, pos)
	self.sys:pin(i, pos.x, pos.y, pos.z)
	self.base_iw[i] = 0
end

-- ---------------------------------------------------------------- queries ---

function RP:get_particle_count() return self.n + 1 end
function RP:get_segment_count() return self.n end
function RP:get_particle_pos(i)
	local s = self.sys
	if not s.X[i] then return nil end
	return {x = s.X[i], y = s.Y[i], z = s.Z[i]}
end

-- fractional index (1 .. n+1) -> interpolated position
function RP:get_point(index)
	local j = math.max(1, math.min(self.n, math.floor(index)))
	local w = math.max(0, math.min(1, index - j))
	local a, b = self:get_particle_pos(j), self:get_particle_pos(j + 1)
	return {x = a.x + (b.x - a.x) * w, y = a.y + (b.y - a.y) * w, z = a.z + (b.z - a.z) * w}
end

-- nearest particle (index, distance, pos) within max_dist of `pos`
function RP:nearest_particle(pos, max_dist)
	local best, bd = nil, (max_dist or math.huge)
	local s = self.sys
	for i = 1, s.n do
		local d = U.length(s.X[i] - pos.x, s.Y[i] - pos.y, s.Z[i] - pos.z)
		if d < bd then best, bd = i, d end
	end
	if best then return best, bd, self:get_particle_pos(best) end
end

-- nearest *point on the rope* as a fractional index (for grabbing between particles)
function RP:nearest_point(pos, max_dist)
	local s = self.sys
	local best, bd = nil, (max_dist or math.huge)
	for j = 1, self.n do
		local ax, ay, az = s.X[j], s.Y[j], s.Z[j]
		local bx, by, bz = s.X[j + 1] - ax, s.Y[j + 1] - ay, s.Z[j + 1] - az
		local l2 = bx * bx + by * by + bz * bz
		local t = 0
		if l2 > 1e-9 then
			t = U.clamp(((pos.x - ax) * bx + (pos.y - ay) * by + (pos.z - az) * bz) / l2, 0, 1)
		end
		local d = U.length(ax + bx * t - pos.x, ay + by * t - pos.y, az + bz * t - pos.z)
		if d < bd then best, bd = j + t, d end
	end
	return best, bd
end

function RP:is_asleep() return self.sys.asleep end
function RP:wake() self.sys:wake() end

-- ---------------------------------------------------------------- mutation ---

-- vec added to particle `index` (nil = every free particle)
function RP:apply_impulse(vec, index)
	local s = self.sys
	if index then
		s:add_velocity(index, vec.x, vec.y, vec.z)
	else
		for i = 1, s.n do
			if s.IW[i] > 0 then s:add_velocity(i, vec.x, vec.y, vec.z) end
		end
	end
end

-- Extend the free end by one segment. Returns true on success.
function RP:add_segment()
	if self.end_anchor then return false end
	local s = self.sys
	local last = s.n
	local px, py, pz = s.X[last], s.Y[last], s.Z[last]
	local dx, dy, dz = px - s.X[last - 1], py - s.Y[last - 1], pz - s.Z[last - 1]
	dx, dy, dz = U.normalize(dx, dy, dz)
	if dx == 0 and dy == 0 and dz == 0 then dy = -1 end
	local i = s:add_particle(px + dx * self.L, py + dy * self.L, pz + dz * self.L, self.radius, 1)
	self.base_iw[i] = 1
	s:add_distance(i - 1, i, self.L)
	self.n = self.n + 1
	self:_spawn_segment(self.n)
	s:wake()
	return true
end

-- Remove the last segment. Returns false when only one is left (remove the rope instead).
function RP:remove_segment()
	if self.n <= 1 or self.end_anchor then return false end
	local sys = self.sys
	local last = sys.n                       -- particle that disappears
	-- anything attached to it must let go first
	for L in pairs(api.get_links()) do
		if L.bb == self and (L.ib >= last or (L.ib2 or 0) >= last) and L.detach_cb then
			L.detach_cb(L, "rope_shortened")
		end
	end
	sys.X[last], sys.Y[last], sys.Z[last] = nil, nil, nil
	sys.PX[last], sys.PY[last], sys.PZ[last] = nil, nil, nil
	sys.IW[last], sys.RAD[last], sys.GROUND[last] = nil, nil, nil
	sys.pins[last], sys.pulls[last] = nil, nil
	sys.n = last - 1
	sys.cons[#sys.cons] = nil
	self.base_iw[last], self.holds[last] = nil, nil
	local obj = self.objs[self.n]            -- the segment that connected them
	if valid(obj) then obj:remove() end
	self.objs[self.n] = nil
	self.n = self.n - 1
	sys:wake()
	return true
end

function RP:set_anchor(pos)
	self.anchor = {x = pos.x, y = pos.y, z = pos.z}
	self.anchored = true
	self:_pin(1, pos)
end

function RP:release_anchor()
	if self.sys:is_pinned(1) then
		self.sys:unpin(1, false)
		self.base_iw[1] = 1
	end
	self.anchored = false
end

-- keep a particle heavy while something hangs on it (less stretch)
function RP:_hold(i)
	self.holds[i] = (self.holds[i] or 0) + 1
	if self.base_iw[i] > 0 then self.sys.IW[i] = 0.12 end
end

function RP:_unhold(i)
	local c = (self.holds[i] or 1) - 1
	self.holds[i] = c > 0 and c or nil
	if c <= 0 and self.base_iw[i] and self.base_iw[i] > 0 then self.sys.IW[i] = self.base_iw[i] end
end

-- ------------------------------------------------------------------- ends ----
-- Make the first or last particle follow something:
--   rope:attach_end("start"|"end", target, opts)
--   target: {x,y,z} | ObjectRef (+opts.offset) | function(rope, which, dt) -> pos or nil
--   opts.on_detach = function(rope, which, reason)
-- Great for leashes, grappling hooks, hanging a rope from a moving thing.
function RP:attach_end(which, target, opts)
	if which ~= "start" and which ~= "end" then return false end
	self:detach_end(which, "replaced")
	self.follow[which] = {target = target, opts = opts or {}}
	self.sys:wake()
	return true
end

function RP:detach_end(which, reason)
	local f = self.follow[which]
	if not f then return false end
	self.follow[which] = nil
	if f.idx and self.sys.X[f.idx] and self.sys:is_pinned(f.idx) then self.sys:unpin(f.idx, true) end
	if which == "start" then self.anchored = false end
	if f.opts.on_detach then f.opts.on_detach(self, which, reason or "detached") end
	return true
end

function RP:_update_follow(dt)
	for which, f in pairs(self.follow) do
		local idx = (which == "start") and 1 or self.sys.n
		if f.idx and f.idx ~= idx and self.sys.X[f.idx] and self.sys:is_pinned(f.idx) then
			self.sys:unpin(f.idx, false)
		end
		f.idx = idx
		local t, pos = f.target, nil
		if type(t) == "function" then
			pos = t(self, which, dt)
		elseif U.is_object(t) then
			if valid(t) then
				pos = t:get_pos()
				local o = f.opts.offset
				if o then pos = {x = pos.x + o.x, y = pos.y + o.y, z = pos.z + o.z} end
			end
		else
			pos = t
		end
		if pos then
			self.sys:pin(idx, pos.x, pos.y, pos.z, dt)
		else
			self:detach_end(which, "target_lost")
		end
	end
end

-- ----------------------------------------------------------------- entities ---

function RP:_spawn_segment(k)
	local s = self.sys
	local obj = core.add_entity({x = s.X[k], y = s.Y[k], z = s.Z[k]}, ROPE_ENTITY)
	if not obj then return end
	obj:set_properties(style_props(self.style, self.L))
	local le = obj:get_luaentity()
	if le then le._rope = self le._seg = k end
	self.objs[k] = obj
end

-- Change how the rope looks, live, for everybody. Missing fields keep their value.
function RP:set_style(style)
	for k, v in pairs(style) do self.style[k] = v end
	local props = style_props(self.style, self.L)
	for _, obj in pairs(self.objs) do
		if valid(obj) then obj:set_properties(props) end
	end
end

function RP:get_style() return self.style end

function RP:update_entities()
	local s = self.sys
	local sgn = api._euler_sign or 1
	for k = 1, self.n do
		local obj = self.objs[k]
		if not valid(obj) then
			self.objs[k] = nil
			self:_spawn_segment(k)
			obj = self.objs[k]
		end
		if obj then
			local ux, uy, uz = U.normalize(s.X[k + 1] - s.X[k], s.Y[k + 1] - s.Y[k], s.Z[k + 1] - s.Z[k])
			if ux == 0 and uy == 0 and uz == 0 then uy = 1 end
			local a, b, c, d, e, f, g, h, i = U.limb_basis(ux, uy, uz, 0, 0, 1, 1, 0, 0)
			local p, y, r = U.euler_from_basis(a, b, c, d, e, f, g, h, i)
			obj:set_pos({x = s.X[k], y = s.Y[k], z = s.Z[k]})
			obj:set_rotation({x = p * sgn, y = y * sgn, z = r * sgn})
		end
	end
end

-- ------------------------------------------------------------ interaction -----

function RP:handle_punch(seg, puncher, tflp, caps, dir)
	if self.on_punch and self.on_punch(self, seg, puncher, tflp, caps, dir) == true then return end
	local dmg = (caps and caps.damage_groups and caps.damage_groups.fleshy) or 1
	dir = dir or {x = 0, y = 0, z = 0}
	local f = 2.5 + dmg * 0.6
	self:apply_impulse({x = dir.x * f, y = dir.y * f, z = dir.z * f}, math.min(self.n + 1, seg + 1))
	self:apply_impulse({x = dir.x * f * 0.5, y = dir.y * f * 0.5, z = dir.z * f * 0.5}, seg)
end

function RP:handle_rightclick(seg, clicker)
	if self.on_rightclick then self.on_rightclick(self, seg, clicker) end
end

-- ------------------------------------------------------------------- body -----

function RP:pre(dt)
	self.age = self.age + dt
	if next(self.follow) then self:_update_follow(dt) end
	if self.lifetime and self.age >= self.lifetime then
		self:remove("timeout")
		return false
	end
	return true
end

function RP:post(dt, stepped)
	if stepped then self:update_entities() end
end

function RP:remove(reason)
	if self.removed then return end
	for which in pairs(self.follow) do self:detach_end(which, "removed") end
	self.removed = true
	ropes[self.id] = nil
	api.unregister_body(self)
	for _, obj in pairs(self.objs) do
		if valid(obj) then obj:remove() end
	end
	self.objs = {}
	if self.on_remove then self.on_remove(self, reason) end
end

function api.get_all_ropes()
	local list = {}
	for _, r in pairs(ropes) do list[#list + 1] = r end
	return list
end

-- all ropes with a particle within `radius` of pos
function api.get_ropes_near(pos, radius)
	local list = {}
	for _, r in pairs(ropes) do
		if r:nearest_particle(pos, radius) then list[#list + 1] = r end
	end
	return list
end

-- called for every rope that gets created (handy for persistence mods)
function api.register_on_rope_created(f) table.insert(api.registered_rope_hooks, f) end

core.register_on_shutdown(function()
	for _, r in ipairs(api.get_all_ropes()) do r:remove("shutdown") end
end)
