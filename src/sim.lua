-- Player Voxelibre Physics API - generic Verlet particle system.
--
-- Particles (spheres) + distance constraints + custom limit callbacks, colliding
-- with world nodes. The humanoid ragdoll and the ropes are built on this, and
-- you can use it directly for your own things.
--
-- Extras: hard pins (immovable at a moving target), soft pulls, and *links*
-- between different systems (two-way coupling: a hanging body pulls on a rope).

local U, W = ...
local Sim = {}
local System = {}
System.__index = System

local sqrt, ceil, min, max = math.sqrt, math.ceil, math.min, math.max

-- opts: gravity, iterations, air_drag, water_drag, lava_drag, friction, ground_damp,
--       restitution, allow_sleep, sleep_speed, sleep_delay, max_substeps
function Sim.new(opts)
	opts = opts or {}
	return setmetatable({
		n = 0,
		X = {}, Y = {}, Z = {}, PX = {}, PY = {}, PZ = {},
		IW = {}, RAD = {}, GROUND = {},
		cons = {}, samples = {}, limits = {}, pulls = {}, pins = {},
		gravity = opts.gravity or 9.81,
		iterations = opts.iterations or 8,
		air_drag = opts.air_drag or 0.12,
		water_drag = opts.water_drag or 3.5,
		lava_drag = opts.lava_drag or 7,
		ground_damp = opts.ground_damp or 1.5,
		friction = opts.friction or 7,
		restitution = opts.restitution or 0.15,
		allow_sleep = opts.allow_sleep ~= false,
		sleep_speed = opts.sleep_speed or 0.12,
		sleep_delay = opts.sleep_delay or 1.5,
		max_substeps = opts.max_substeps or 10,
		max_disp = 0.5,
		last_h = 0.02,
		asleep = false,
		rest_time = 0,
		impact = 0,
		impact_index = nil,
		on_contact = nil,
		_h = 0.02,
	}, System)
end

function System:add_particle(x, y, z, radius, invmass)
	local i = self.n + 1
	self.n = i
	self.X[i], self.Y[i], self.Z[i] = x, y, z
	self.PX[i], self.PY[i], self.PZ[i] = x, y, z
	self.RAD[i] = radius or 0.1
	self.IW[i] = invmass or 1
	self.GROUND[i] = false
	return i
end

-- kind: nil/"eq" keeps distance, "min" keeps >= len, "max" keeps <= len.
function System:add_distance(i, j, len, kind)
	if not len then
		len = U.length(self.X[j] - self.X[i], self.Y[j] - self.Y[i], self.Z[j] - self.Z[i])
	end
	local k = 0
	if kind == "min" then k = 1 elseif kind == "max" then k = 2 end
	local c = {i, j, len, k}
	self.cons[#self.cons + 1] = c
	return c
end

function System:remove_constraint(c)
	for k, v in ipairs(self.cons) do
		if v == c then table.remove(self.cons, k) return true end
	end
end

function System:add_sample(i, j, t, radius)
	local s = {i, j, t, radius}
	self.samples[#self.samples + 1] = s
	return s
end

function System:remove_sample(s)
	for k, v in ipairs(self.samples) do
		if v == s then table.remove(self.samples, k) return true end
	end
end

function System:add_limit(fn)
	self.limits[#self.limits + 1] = fn
end

-- Pull particle i towards (x,y,z) every substep. strength 0..1 (1 = snap).
function System:pull(i, x, y, z, strength)
	self.pulls[i] = {x, y, z, U.clamp(strength or 0.3, 0, 1)}
	self.asleep = false
	self.rest_time = 0
end

function System:release(i)
	self.pulls[i] = nil
end

-- Hard pin: the particle becomes immovable and sits exactly at (x,y,z) (call again
-- every step to move it). `dt` (optional) lets us remember the pin's velocity so
-- unpin(i, true) can throw the particle.
function System:pin(i, x, y, z, dt)
	local p = self.pins[i]
	if not p then
		p = {x, y, z, iw = self.IW[i], vx = 0, vy = 0, vz = 0}
		self.pins[i] = p
		self.IW[i] = 0
	elseif dt and dt > 0 then
		local k = 0.5
		p.vx = p.vx * (1 - k) + (x - p[1]) / dt * k
		p.vy = p.vy * (1 - k) + (y - p[2]) / dt * k
		p.vz = p.vz * (1 - k) + (z - p[3]) / dt * k
	end
	p[1], p[2], p[3] = x, y, z
	self.asleep = false
	self.rest_time = 0
end

function System:is_pinned(i) return self.pins[i] ~= nil end

function System:unpin(i, keep_velocity)
	local p = self.pins[i]
	if not p then return end
	self.IW[i] = p.iw
	self.pins[i] = nil
	if keep_velocity then
		self:set_velocity(i, p.vx, p.vy, p.vz)
	else
		self:set_velocity(i, 0, 0, 0)
	end
end

function System:get_pos(i)
	return self.X[i], self.Y[i], self.Z[i]
end

function System:set_pos(i, x, y, z, keep_velocity)
	if keep_velocity then
		local dx, dy, dz = x - self.X[i], y - self.Y[i], z - self.Z[i]
		self.PX[i], self.PY[i], self.PZ[i] = self.PX[i] + dx, self.PY[i] + dy, self.PZ[i] + dz
	else
		self.PX[i], self.PY[i], self.PZ[i] = x, y, z
	end
	self.X[i], self.Y[i], self.Z[i] = x, y, z
end

function System:get_velocity(i)
	local h = self.last_h
	return (self.X[i] - self.PX[i]) / h, (self.Y[i] - self.PY[i]) / h, (self.Z[i] - self.PZ[i]) / h
end

function System:set_velocity(i, vx, vy, vz)
	local h = self.last_h
	self.PX[i], self.PY[i], self.PZ[i] = self.X[i] - vx * h, self.Y[i] - vy * h, self.Z[i] - vz * h
	self.asleep = false
	self.rest_time = 0
end

function System:add_velocity(i, vx, vy, vz)
	local h = self.last_h
	self.PX[i], self.PY[i], self.PZ[i] = self.PX[i] - vx * h, self.PY[i] - vy * h, self.PZ[i] - vz * h
	self.asleep = false
	self.rest_time = 0
end

function System:max_speed()
	local h, m = self.last_h, 0
	for i = 1, self.n do
		local dx, dy, dz = self.X[i] - self.PX[i], self.Y[i] - self.PY[i], self.Z[i] - self.PZ[i]
		local d2 = dx * dx + dy * dy + dz * dz
		if d2 > m then m = d2 end
	end
	return sqrt(m) / h
end

function System:wake()
	self.asleep = false
	self.rest_time = 0
end

-- ---------------------------------------------------------------- contacts --

local function respond(s, i, ox, oy, oz, nx, ny, nz, h)
	local X, Y, Z = s.X, s.Y, s.Z
	local vx, vy, vz = ox - s.PX[i], oy - s.PY[i], oz - s.PZ[i]
	local vn = vx * nx + vy * ny + vz * nz
	local tx, ty, tz = vx - nx * vn, vy - ny * vn, vz - nz * vn
	local mu = 1 - math.exp(-s.friction * h)
	tx, ty, tz = tx * (1 - mu), ty * (1 - mu), tz * (1 - mu)
	local vn2 = vn
	if vn < 0 then
		local speed = -vn / h
		vn2 = (speed > 1.5) and (-vn * s.restitution) or 0
		if speed > s.impact then
			s.impact = speed
			s.impact_index = i
		end
		if s.on_contact then s.on_contact(s, i, speed, nx, ny, nz) end
	end
	s.PX[i] = X[i] - (tx + nx * vn2)
	s.PY[i] = Y[i] - (ty + ny * vn2)
	s.PZ[i] = Z[i] - (tz + nz * vn2)
	s.GROUND[i] = ny > 0.5
end

local function collide(s, h)
	local X, Y, Z, RAD, push = s.X, s.Y, s.Z, s.RAD, W.push_out_sphere
	for i = 1, s.n do
		local r = RAD[i]
		if r > 0 then
			local ox, oy, oz = X[i], Y[i], Z[i]
			local hit, x, y, z, nx, ny, nz = push(ox, oy, oz, r)
			if hit then
				X[i], Y[i], Z[i] = x, y, z
				respond(s, i, ox, oy, oz, nx, ny, nz, h)
			else
				s.GROUND[i] = false
			end
		end
	end
	local samples = s.samples
	for k = 1, #samples do
		local sm = samples[k]
		local i, j, t = sm[1], sm[2], sm[3]
		local sx = X[i] + (X[j] - X[i]) * t
		local sy = Y[i] + (Y[j] - Y[i]) * t
		local sz = Z[i] + (Z[j] - Z[i]) * t
		local hit, x, y, z, nx, ny, nz = push(sx, sy, sz, sm[4])
		if hit then
			local dx, dy, dz = x - sx, y - sy, z - sz
			local oix, oiy, oiz = X[i], Y[i], Z[i]
			local ojx, ojy, ojz = X[j], Y[j], Z[j]
			X[i], Y[i], Z[i] = oix + dx, oiy + dy, oiz + dz
			X[j], Y[j], Z[j] = ojx + dx, ojy + dy, ojz + dz
			respond(s, i, oix, oiy, oiz, nx, ny, nz, h)
			respond(s, j, ojx, ojy, ojz, nx, ny, nz, h)
		end
	end
end

local function solve_constraints(s)
	local X, Y, Z, IW = s.X, s.Y, s.Z, s.IW
	local cons = s.cons
	for k = 1, #cons do
		local c = cons[k]
		local i, j = c[1], c[2]
		local dx, dy, dz = X[j] - X[i], Y[j] - Y[i], Z[j] - Z[i]
		local d = sqrt(dx * dx + dy * dy + dz * dz)
		if d > 1e-9 then
			local len, kind = c[3], c[4]
			if not ((kind == 1 and d >= len) or (kind == 2 and d <= len)) then
				local wi, wj = IW[i], IW[j]
				local ws = wi + wj
				if ws > 0 then
					local f = (d - len) / (d * ws)
					X[i], Y[i], Z[i] = X[i] + dx * f * wi, Y[i] + dy * f * wi, Z[i] + dz * f * wi
					X[j], Y[j], Z[j] = X[j] - dx * f * wj, Y[j] - dy * f * wj, Z[j] - dz * f * wj
				end
			end
		end
	end
end

local function enforce_pins(s)
	local X, Y, Z, PX, PY, PZ = s.X, s.Y, s.Z, s.PX, s.PY, s.PZ
	for i, p in pairs(s.pins) do
		X[i], Y[i], Z[i] = p[1], p[2], p[3]
		PX[i], PY[i], PZ[i] = p[1], p[2], p[3]
	end
end

-- ------------------------------------------------------------------- steps --

function System:integrate(h)
	local n, X, Y, Z, PX, PY, PZ, IW = self.n, self.X, self.Y, self.Z, self.PX, self.PY, self.PZ, self.IW
	self._h = h
	enforce_pins(self)
	local ratio = h / self.last_h
	local g = self.gravity
	local maxd = self.max_disp
	local touching = false
	for i = 1, n do if self.GROUND[i] then touching = true break end end
	local gdamp = touching and (1 - min(self.ground_damp * h, 0.5)) or 1

	for i = 1, n do
		if IW[i] > 0 then
			local x, y, z = X[i], Y[i], Z[i]
			local vx, vy, vz = (x - PX[i]) * ratio, (y - PY[i]) * ratio, (z - PZ[i]) * ratio
			local drag, grav = self.air_drag, g
			local liq = W.liquid_at(x, y, z)
			if liq == 1 then drag, grav = self.water_drag, g * 0.15
			elseif liq == 2 then drag, grav = self.lava_drag, g * 0.1 end
			local damp = (1 - min(drag * h, 0.9)) * gdamp
			vx, vy, vz = vx * damp, vy * damp, vz * damp
			vy = vy - grav * h * h
			local d2 = vx * vx + vy * vy + vz * vz
			if d2 > maxd * maxd then
				local sc = maxd / sqrt(d2)
				vx, vy, vz = vx * sc, vy * sc, vz * sc
			end
			PX[i], PY[i], PZ[i] = x, y, z
			X[i], Y[i], Z[i] = x + vx, y + vy, z + vz
		end
	end

	for i, p in pairs(self.pulls) do
		local k = p[4]
		X[i], Y[i], Z[i] = X[i] + (p[1] - X[i]) * k, Y[i] + (p[2] - Y[i]) * k, Z[i] + (p[3] - Z[i]) * k
	end
end

function System:iterate(it, iters)
	solve_constraints(self)
	local limits = self.limits
	for k = 1, #limits do limits[k](self, self._h) end
	if it == ceil(iters / 2) or it == iters then collide(self, self._h) end
end

function System:finish(h)
	enforce_pins(self)
	self.last_h = h
end

function System:substep(h)
	self:integrate(h)
	local iters = self.iterations
	for it = 1, iters do self:iterate(it, iters) end
	self:finish(h)
end

function System:step(dt)
	if dt <= 0 then return end
	if dt > 0.2 then dt = 0.2 end
	local vmax = self:max_speed()
	local target = U.clamp(0.3 / max(vmax, 1), 0.004, 0.02)
	local n = ceil(dt / target)
	if n > self.max_substeps then n = self.max_substeps end
	local h = dt / n
	for _ = 1, n do self:substep(h) end

	if self.allow_sleep then
		if self:max_speed() < self.sleep_speed then
			self.rest_time = self.rest_time + dt
			if self.rest_time > self.sleep_delay then self.asleep = true end
		else
			self.rest_time = 0
		end
	end
end

-- While asleep: test whether the body would still stay put (support removed?).
function System:probe()
	local n = self.n
	local sx, sy, sz, spx, spy, spz, slh = {}, {}, {}, {}, {}, {}, self.last_h
	for i = 1, n do
		sx[i], sy[i], sz[i] = self.X[i], self.Y[i], self.Z[i]
		spx[i], spy[i], spz[i] = self.PX[i], self.PY[i], self.PZ[i]
	end
	local saved_impact, saved_idx = self.impact, self.impact_index
	self:substep(0.05)
	local moved = false
	for i = 1, n do
		local dx, dy, dz = self.X[i] - sx[i], self.Y[i] - sy[i], self.Z[i] - sz[i]
		if dx * dx + dy * dy + dz * dz > (self.probe_eps or 1e-5) then moved = true break end
	end
	if moved then
		self.asleep = false
		self.rest_time = 0
	else
		for i = 1, n do
			self.X[i], self.Y[i], self.Z[i] = sx[i], sy[i], sz[i]
			self.PX[i], self.PY[i], self.PZ[i] = spx[i], spy[i], spz[i]
		end
		self.last_h = slh
	end
	self.impact, self.impact_index = saved_impact, saved_idx
	return moved
end

-- ------------------------------------------------------------------- links --
-- A link keeps particle `ia` of system `sa` within `len` of a point of system `sb`:
-- the point sits between particles `ib` and `ib2` at fraction `wt` (0..1).
-- It is solved together with both systems, so forces go both ways.
-- L = {sa=, ia=, sb=, ib=, ib2=, wt=, len=, k=}

local function solve_link(L)
	local A, B = L.sa, L.sb
	local ia, ib, ib2, wt = L.ia, L.ib, L.ib2 or L.ib, L.wt or 0
	local px = B.X[ib] * (1 - wt) + B.X[ib2] * wt
	local py = B.Y[ib] * (1 - wt) + B.Y[ib2] * wt
	local pz = B.Z[ib] * (1 - wt) + B.Z[ib2] * wt
	local dx, dy, dz = px - A.X[ia], py - A.Y[ia], pz - A.Z[ia]
	local d = sqrt(dx * dx + dy * dy + dz * dz)
	local len = L.len or 0
	if d <= len or d < 1e-9 then return end
	local wa = A.IW[ia]
	local w1, w2 = B.IW[ib], B.IW[ib2]
	local wb = (1 - wt) * (1 - wt) * w1 + wt * wt * w2
	local ws = wa + wb
	if ws <= 0 then return end
	local lam = (d - len) / (d * ws) * (L.k or 0.5)
	A.X[ia], A.Y[ia], A.Z[ia] = A.X[ia] + dx * lam * wa, A.Y[ia] + dy * lam * wa, A.Z[ia] + dz * lam * wa
	local c1, c2 = (1 - wt) * w1 * lam, wt * w2 * lam
	B.X[ib], B.Y[ib], B.Z[ib] = B.X[ib] - dx * c1, B.Y[ib] - dy * c1, B.Z[ib] - dz * c1
	if c2 ~= 0 then
		B.X[ib2], B.Y[ib2], B.Z[ib2] = B.X[ib2] - dx * c2, B.Y[ib2] - dy * c2, B.Z[ib2] - dz * c2
	end
end

-- Step several systems together (needed when links connect them).
function Sim.step_group(systems, links, dt)
	if dt <= 0 then return end
	if dt > 0.2 then dt = 0.2 end
	local vmax, iters, maxsub = 0, 1, 1
	for _, s in ipairs(systems) do
		vmax = max(vmax, s:max_speed())
		iters = max(iters, s.iterations)
		maxsub = max(maxsub, s.max_substeps)
	end
	local target = U.clamp(0.3 / max(vmax, 1), 0.004, 0.02)
	local n = ceil(dt / target)
	if n > maxsub then n = maxsub end
	local h = dt / n
	for _ = 1, n do
		for _, s in ipairs(systems) do s:integrate(h) end
		for it = 1, iters do
			for _, s in ipairs(systems) do s:iterate(it, iters) end
			for _, L in ipairs(links) do solve_link(L) end
		end
		for _, s in ipairs(systems) do s:finish(h) end
	end
	for _, s in ipairs(systems) do s.asleep = false s.rest_time = 0 end
end

return Sim
