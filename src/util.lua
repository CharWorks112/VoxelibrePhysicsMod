-- Player Voxelibre Physics API - small math / helper library
-- Coordinate conventions are Luanti's: X right, Y up, Z forward (left handed).
-- "Entity rotation" means the right-handed Z-X-Y convention that
-- ObjectRef:set_rotation() uses (roll first, then pitch, then yaw).

local U = {}

local sqrt, abs, floor, ceil = math.sqrt, math.abs, math.floor, math.ceil
local sin, cos, asin = math.sin, math.cos, math.asin
local atan2 = math.atan2 or math.atan

U.atan2 = atan2

function U.clamp(v, lo, hi)
	if v < lo then return lo elseif v > hi then return hi end
	return v
end

function U.length(x, y, z)
	return sqrt(x * x + y * y + z * z)
end

-- returns nx, ny, nz, length  (zero vector if too short)
function U.normalize(x, y, z)
	local l = sqrt(x * x + y * y + z * z)
	if l < 1e-9 then return 0, 0, 0, 0 end
	return x / l, y / l, z / l, l
end

function U.dot(ax, ay, az, bx, by, bz)
	return ax * bx + ay * by + az * bz
end

function U.cross(ax, ay, az, bx, by, bz)
	return ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
end

-- Rotate a vector around Y by a Luanti yaw (+Z turns towards -X).
function U.rot_yaw(yaw, x, y, z)
	local s, c = sin(yaw), cos(yaw)
	return x * c - z * s, y, x * s + z * c
end

-- yaw -> forward unit vector (x, z)
function U.yaw_to_dir(yaw)
	return -sin(yaw), cos(yaw)
end

-- Orthonormal basis (right, up, forward) = columns of the rotation matrix
-- for an *entity* rotation (pitch, yaw, roll). Returns 9 numbers.
function U.basis_from_euler(pitch, yaw, roll)
	local a, b, c = -yaw, -pitch, -roll
	local ca, sa, cb, sb, cc, sc = cos(a), sin(a), cos(b), sin(b), cos(c), sin(c)
	local r00 = ca * cc + sa * sb * sc
	local r01 = -ca * sc + sa * sb * cc
	local r02 = sa * cb
	local r10 = cb * sc
	local r11 = cb * cc
	local r12 = -sb
	local r20 = -sa * cc + ca * sb * sc
	local r21 = sa * sc + ca * sb * cc
	local r22 = ca * cb
	return r00, r10, r20,  r01, r11, r21,  r02, r12, r22
end

-- Inverse of basis_from_euler. Returns pitch, yaw, roll for ObjectRef:set_rotation.
function U.euler_from_basis(rx, ry, rz, ux, uy, uz, fx, fy, fz)
	local sb = U.clamp(-fy, -1, 1)
	local b = asin(sb)
	local a, c
	if abs(sb) > 0.99999 then
		c = 0
		if sb > 0 then a = atan2(ux, rx) else a = atan2(-ux, rx) end
	else
		a = atan2(fx, fz)
		c = atan2(ry, uy)
	end
	return -b, -a, -c
end

-- Orthonormal limb basis. (ux,uy,uz) is the limb's local +Y, (tf*) the forward
-- hint (torso forward), (tu*) a fallback hint (torso up). Returns r, u, f.
function U.limb_basis(ux, uy, uz, tfx, tfy, tfz, tux, tuy, tuz)
	local hx, hy, hz = tfx, tfy, tfz
	if abs(ux * hx + uy * hy + uz * hz) > 0.9 then
		hx, hy, hz = tux, tuy, tuz
		if abs(ux * hx + uy * hy + uz * hz) > 0.9 then hx, hy, hz = 1, 0, 0 end
	end
	local d = ux * hx + uy * hy + uz * hz
	local fx, fy, fz = U.normalize(hx - ux * d, hy - uy * d, hz - uz * d)
	local rx, ry, rz = U.cross(ux, uy, uz, fx, fy, fz)
	return rx, ry, rz, ux, uy, uz, fx, fy, fz
end

-- Is `t` an ObjectRef (userdata in the engine)? Plain vectors are tables with x/y/z.
function U.is_object(t)
	return type(t) == "userdata" or (type(t) == "table" and t.x == nil and type(t.get_pos) == "function")
end

-- Settings helpers
local PREFIX = "player_voxelibre_physics_api."

function U.setting_number(name, default)
	local v = tonumber(core.settings:get(PREFIX .. name))
	if v == nil then return default end
	return v
end

function U.setting_bool(name, default)
	local v = core.settings:get_bool(PREFIX .. name)
	if v == nil then return default end
	return v
end

U.floor, U.ceil, U.sqrt, U.abs = floor, ceil, sqrt, abs

return U
