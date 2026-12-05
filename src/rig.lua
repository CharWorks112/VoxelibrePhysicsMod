-- Player Voxelibre Physics API - humanoid rig built on the Verlet system.
--
-- Skeleton (all in nodes, feet at origin, facing +Z, X = player's right):
--   torso : N(neck) P(pelvis) SR SL (shoulders) HR HL (hips)  -- rigid, braced
--   head  : N -> HT        arms : S? -> hand        legs : H? -> foot
-- Every body part entity is placed/rotated from these particles.

local U, Sim = ...
local Rig = {}
Rig.__index = Rig

Rig.PARTS = {"torso", "head", "arm_r", "arm_l", "leg_r", "leg_l"}

-- rest pose: name = {x, y, z, collision radius, inverse mass}
local REST = {
	N  = {0,    1.3515, 0, 0.14, 0.4},
	P  = {0,    0.675,  0, 0.14, 0.4},
	SR = { 0.30, 1.2515, 0, 0.13, 0.4},
	SL = {-0.30, 1.2515, 0, 0.13, 0.4},
	HR = { 0.10, 0.675, 0, 0.13, 0.4},
	HL = {-0.10, 0.675, 0, 0.13, 0.4},
	HT = {0,    1.7515, 0, 0.0,  1.0},
	AR = { 0.30, 0.7815, 0, 0.12, 1.0},
	AL = {-0.30, 0.7815, 0, 0.12, 1.0},
	FR = { 0.10, 0.14,  0, 0.14, 1.0},
	FL = {-0.10, 0.14,  0, 0.14, 1.0},
}
local TORSO = {"N", "P", "SR", "SL", "HR", "HL"}
local TORSO_PIVOT_ABOVE_P = 0.34   -- torso mesh pivot is 0.34 above the pelvis point

-- which particles belong to which part (used for punch impulses)
Rig.PART_PARTICLES = {
	torso = {"N", "P", "SR", "SL", "HR", "HL"},
	head  = {"N", "HT"},
	arm_r = {"SR", "AR"}, arm_l = {"SL", "AL"},
	leg_r = {"HR", "FR"}, leg_l = {"HL", "FL"},
}

-- the free end of each part (used for pulling / grabbing)
Rig.PART_END = {torso = "P", head = "HT", arm_r = "AR", arm_l = "AL", leg_r = "FR", leg_l = "FL"}

-- the joint end of each part (where it hangs from)
Rig.PART_JOINT = {torso = "N", head = "N", arm_r = "SR", arm_l = "SL", leg_r = "HR", leg_l = "HL"}

-- opts: initial pose offset ox,oy,oz (feet), yaw
function Rig.new(sys, ox, oy, oz, yaw)
	local self = setmetatable({sys = sys, idx = {}}, Rig)
	local idx = self.idx
	for name, d in pairs(REST) do
		local x, y, z = U.rot_yaw(yaw, d[1], d[2], d[3])
		idx[name] = sys:add_particle(ox + x, oy + y, oz + z, d[4], d[5])
	end
	local function link(a, b, kind, len)
		local A, B = REST[a], REST[b]
		local l = len or U.length(A[1] - B[1], A[2] - B[2], A[3] - B[3])
		sys:add_distance(idx[a], idx[b], l, kind)
	end
	-- rigid, fully cross-braced torso
	for i = 1, #TORSO do
		for j = i + 1, #TORSO do link(TORSO[i], TORSO[j]) end
	end
	link("N", "HT")
	link("SR", "AR"); link("SL", "AL")
	link("HR", "FR"); link("HL", "FL")
	-- legs may not cross through each other
	link("FR", "FL", "min", 0.2)

	-- collision samples along limbs so thin edges can't slip through
	sys:add_sample(idx.N, idx.HT, 0.5, 0.23)
	sys:add_sample(idx.N, idx.P, 0.5, 0.17)
	sys:add_sample(idx.SR, idx.AR, 0.5, 0.12)
	sys:add_sample(idx.SL, idx.AL, 0.5, 0.12)
	sys:add_sample(idx.HR, idx.FR, 0.5, 0.13)
	sys:add_sample(idx.HL, idx.FL, 0.5, 0.13)

	sys:add_limit(function(s) self:apply_limits(s) end)
	return self
end

-- torso frame (right, up, forward)
function Rig:torso_frame()
	local s, I = self.sys, self.idx
	local X, Y, Z = s.X, s.Y, s.Z
	local ux, uy, uz = U.normalize(X[I.N] - X[I.P], Y[I.N] - Y[I.P], Z[I.N] - Z[I.P])
	local rx, ry, rz = X[I.SR] - X[I.SL], Y[I.SR] - Y[I.SL], Z[I.SR] - Z[I.SL]
	local d = rx * ux + ry * uy + rz * uz
	rx, ry, rz = U.normalize(rx - ux * d, ry - uy * d, rz - uz * d)
	local fx, fy, fz = U.cross(rx, ry, rz, ux, uy, uz)
	return rx, ry, rz, ux, uy, uz, fx, fy, fz
end

local function move(s, i, x, y, z)
	s.X[i], s.Y[i], s.Z[i] = s.X[i] + x, s.Y[i] + y, s.Z[i] + z
end

-- Move `a` by +c and `b` by -c, split by inverse mass so momentum is conserved
-- (limits must not pump energy into the system).
local function pair_move(s, a, b, cx, cy, cz)
	local wa, wb = s.IW[a], s.IW[b]
	local ws = wa + wb
	if ws <= 0 then return end
	local fa, fb = wa / ws, wb / ws
	move(s, a, cx * fa, cy * fa, cz * fa)
	move(s, b, -cx * fb, -cy * fb, -cz * fb)
end

-- Anatomical joint limits, applied on the limb end only (the torso is "heavy").
function Rig:apply_limits(s)
	local I, X, Y, Z = self.idx, s.X, s.Y, s.Z
	local rx, ry, rz, ux, uy, uz, fx, fy, fz = self:torso_frame()

	local skip = self.skip or {}
	-- legs
	for side = (skip.legs and 0 or 1), -1, -2 do
		local hip, foot = (side == 1) and I.HR or I.HL, (side == 1) and I.FR or I.FL
		local dx, dy, dz = X[foot] - X[hip], Y[foot] - Y[hip], Z[foot] - Z[hip]
		local len = U.length(dx, dy, dz)
		if len > 1e-6 then
			local dr, du, df = U.dot(dx, dy, dz, rx, ry, rz), U.dot(dx, dy, dz, ux, uy, uz), U.dot(dx, dy, dz, fx, fy, fz)
			local cx, cy, cz = 0, 0, 0
			if df < -0.42 * len then
				local k = -0.42 * len - df
				cx, cy, cz = cx + fx * k, cy + fy * k, cz + fz * k
			end
			if du > 0.55 * len then
				local k = du - 0.55 * len
				cx, cy, cz = cx - ux * k, cy - uy * k, cz - uz * k
			end
			local sdr = side * dr
			if sdr > 0.85 * len then
				local k = (sdr - 0.85 * len) * side
				cx, cy, cz = cx - rx * k, cy - ry * k, cz - rz * k
			elseif sdr < -0.15 * len then
				local k = (-0.15 * len - sdr) * side
				cx, cy, cz = cx + rx * k, cy + ry * k, cz + rz * k
			end
			if cx ~= 0 or cy ~= 0 or cz ~= 0 then pair_move(s, foot, hip, cx, cy, cz) end
		end
	end

	-- arms: hanging arms may not sink into the torso
	for side = (skip.arms and 0 or 1), -1, -2 do
		local sh, hand = (side == 1) and I.SR or I.SL, (side == 1) and I.AR or I.AL
		local dx, dy, dz = X[hand] - X[sh], Y[hand] - Y[sh], Z[hand] - Z[sh]
		local len = U.length(dx, dy, dz)
		if len > 1e-6 then
			local dr, du = U.dot(dx, dy, dz, rx, ry, rz), U.dot(dx, dy, dz, ux, uy, uz)
			local sdr = side * dr
			if du < 0.2 * len and sdr < -0.2 * len then
				local k = (-0.2 * len - sdr) * side
				pair_move(s, hand, sh, rx * k, ry * k, rz * k)
			end
		end
		-- hand vs torso capsule (N-P axis)
		local ax, ay, az = X[I.P], Y[I.P], Z[I.P]
		local bx, by, bz = X[I.N] - ax, Y[I.N] - ay, Z[I.N] - az
		local bl2 = bx * bx + by * by + bz * bz
		if bl2 > 1e-9 then
			local t = U.clamp(((X[hand] - ax) * bx + (Y[hand] - ay) * by + (Z[hand] - az) * bz) / bl2, 0, 1)
			local px, py, pz = ax + bx * t, ay + by * t, az + bz * t
			local ex, ey, ez = X[hand] - px, Y[hand] - py, Z[hand] - pz
			local d = U.length(ex, ey, ez)
			local R = 0.27
			if d < R and d > 1e-6 then
				local k = (R - d) / d
				pair_move(s, hand, I.P, ex * k * 0.5, ey * k * 0.5, ez * k * 0.5)
				pair_move(s, hand, I.N, ex * k * 0.5, ey * k * 0.5, ez * k * 0.5)
			end
		end
	end

	-- head: cone limit around the torso's up axis
	if not skip.head then
		local dx, dy, dz = X[I.HT] - X[I.N], Y[I.HT] - Y[I.N], Z[I.HT] - Z[I.N]
		local len = U.length(dx, dy, dz)
		if len > 1e-6 then
			local du = U.dot(dx, dy, dz, ux, uy, uz) / len
			local lim = 0.45
			if du < lim then
				local hx, hy, hz = dx - ux * du * len, dy - uy * du * len, dz - uz * du * len
				local hl = U.length(hx, hy, hz)
				local sidew = math.sqrt(1 - lim * lim)
				local nx, ny, nz
				if hl > 1e-6 then
					nx = ux * lim + hx / hl * sidew
					ny = uy * lim + hy / hl * sidew
					nz = uz * lim + hz / hl * sidew
				else
					nx, ny, nz = ux, uy, uz
				end
				local cx, cy, cz = X[I.N] + nx * len - X[I.HT], Y[I.N] + ny * len - Y[I.HT], Z[I.N] + nz * len - Z[I.HT]
				pair_move(s, I.HT, I.N, cx, cy, cz)
			end
		end
	end
end

-- Position of the head centre / camera spot.
function Rig:head_camera_pos()
	local s, I = self.sys, self.idx
	local ux, uy, uz = U.normalize(s.X[I.HT] - s.X[I.N], s.Y[I.HT] - s.Y[I.N], s.Z[I.HT] - s.Z[I.N])
	local rx, ry, rz, tux, tuy, tuz, tfx, tfy, tfz = self:torso_frame()
	local _, _, _, _, _, _, fx, fy, fz = U.limb_basis(ux, uy, uz, tfx, tfy, tfz, tux, tuy, tuz)
	return s.X[I.N] + ux * 0.27 + fx * 0.1, s.Y[I.N] + uy * 0.27 + fy * 0.1, s.Z[I.N] + uz * 0.27 + fz * 0.1
end

function Rig:pelvis_pos()
	local s, I = self.sys, self.idx
	return s.X[I.P], s.Y[I.P], s.Z[I.P]
end

-- Returns a table  part -> {x, y, z, pitch, yaw, roll}  (entity rotation)
function Rig:transforms()
	local s, I = self.sys, self.idx
	local X, Y, Z = s.X, s.Y, s.Z
	local rx, ry, rz, ux, uy, uz, fx, fy, fz = self:torso_frame()
	local out = {}

	local p, y, r = U.euler_from_basis(rx, ry, rz, ux, uy, uz, fx, fy, fz)
	out.torso = {X[I.P] + ux * TORSO_PIVOT_ABOVE_P, Y[I.P] + uy * TORSO_PIVOT_ABOVE_P,
		Z[I.P] + uz * TORSO_PIVOT_ABOVE_P, p, y, r}

	local function limb(name, from, to, flip)
		-- mesh +Y points from the free end back to the joint (hanging limbs)
		local dx, dy, dz = X[from] - X[to], Y[from] - Y[to], Z[from] - Z[to]
		if flip then dx, dy, dz = -dx, -dy, -dz end
		local lux, luy, luz = U.normalize(dx, dy, dz)
		if lux == 0 and luy == 0 and luz == 0 then lux, luy, luz = ux, uy, uz end
		local a, b, c, d, e, f, g, h, i = U.limb_basis(lux, luy, luz, fx, fy, fz, ux, uy, uz)
		local pp, yy, rr = U.euler_from_basis(a, b, c, d, e, f, g, h, i)
		out[name] = {X[from], Y[from], Z[from], pp, yy, rr}
	end
	limb("arm_r", I.SR, I.AR)
	limb("arm_l", I.SL, I.AL)
	limb("leg_r", I.HR, I.FR)
	limb("leg_l", I.HL, I.FL)
	limb("head", I.N, I.HT, true)   -- head hangs *up* from the neck
	return out
end

-- Put both arms straight up (used when hanging from something).
function Rig:pose_arms_up()
	local s, I = self.sys, self.idx
	local rx, ry, rz, ux, uy, uz = self:torso_frame()
	for _, side in ipairs({{"SR", "AR", 1}, {"SL", "AL", -1}}) do
		local sh, hand = I[side[1]], I[side[2]]
		local x = s.X[sh] + ux * 0.47 + rx * 0.05 * side[3]
		local y = s.Y[sh] + uy * 0.47 + ry * 0.05 * side[3]
		local z = s.Z[sh] + uz * 0.47 + rz * 0.05 * side[3]
		s:set_pos(hand, x, y, z)
	end
end

-- Give all particles an initial velocity (vx,vy,vz) plus a forward topple that
-- grows with height, so the body falls in the direction it faces.
function Rig:launch(vx, vy, vz, yaw, topple)
	local s, I = self.sys, self.idx
	local dx, dz = U.yaw_to_dir(yaw)
	local oy = s.Y[I.FR] - 0.14
	for name, i in pairs(I) do
		local hgt = math.max(0, (s.Y[i] - oy)) / 1.75
		local k = (topple or 0) * hgt * hgt
		s:set_velocity(i, vx + dx * k, vy, vz + dz * k)
	end
end

-- Add a velocity (impulse) to the particles of a part (or all when part == nil).
function Rig:impulse(part, vx, vy, vz)
	local s, I = self.sys, self.idx
	if part and Rig.PART_PARTICLES[part] then
		for _, n in ipairs(Rig.PART_PARTICLES[part]) do s:add_velocity(I[n], vx, vy, vz) end
	else
		for _, i in pairs(I) do s:add_velocity(i, vx, vy, vz) end
	end
end

return Rig
