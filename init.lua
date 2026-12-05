-- Player Voxelibre Physics API
-- Ragdoll physics for the VoxeLibre player model, plus a reusable physics API.

local modname = core.get_current_modname()
local modpath = core.get_modpath(modname)

local api = {
	version = 4,
	modname = modname,
}
_G[modname] = api
rawset(_G, "pvp_api", api) -- short alias

local function load(file, ...)
	return assert(loadfile(modpath .. "/src/" .. file))(...)
end

local U = load("util.lua")
local W = load("world.lua", U)
local Sim = load("sim.lua", U, W)
local Rig = load("rig.lua", U, Sim)
local E = loadfile(modpath .. "/src/entities.lua")(U, Rig, modpath, modname)

api.util, api.world, api.sim, api.rig = U, W, Sim, Rig
api.Sim = Sim         -- api.Sim.new(opts) -> raw particle system (see API.md)
api.Rig = Rig

-- Verify our rotation maths against the engine (vector.rotate uses the same
-- convention as ObjectRef:set_rotation). Falls back to flipped signs if needed.
do
	api._euler_sign = 1
	if vector and vector.rotate then
		local function close(a, b) return math.abs(a - b) < 1e-3 end
		local function check(sign)
			local p, y, r = 0.4, 1.1, -0.7
			local rot = vector.new(p * sign, y * sign, r * sign)
			local rx, ry, rz, ux, uy, uz, fx, fy, fz = U.basis_from_euler(p, y, r)
			local a = vector.rotate(vector.new(1, 0, 0), rot)
			local b = vector.rotate(vector.new(0, 1, 0), rot)
			local c = vector.rotate(vector.new(0, 0, 1), rot)
			return close(a.x, rx) and close(a.y, ry) and close(a.z, rz)
				and close(b.x, ux) and close(b.y, uy) and close(b.z, uz)
				and close(c.x, fx) and close(c.y, fy) and close(c.z, fz)
		end
		if not check(1) then
			if check(-1) then
				api._euler_sign = -1
				core.log("warning", "[" .. modname .. "] rotation convention differs from expectation, using flipped signs")
			else
				core.log("warning", "[" .. modname .. "] could not verify rotation convention, body parts may look rotated wrongly")
			end
		end
	end
end

load("visibility.lua", U, api)
load("stepper.lua", U, W, Sim, api)
load("attach.lua", U, W, api)
load("ragdoll.lua", U, W, Sim, Rig, E, api)
load("rope.lua", U, W, Sim, Rig, api)
load("prop.lua", U, W, Sim, Rig, api)
load("hang.lua", U, api)
load("drag.lua", U, api)
load("commands.lua", U, api)

core.log("action", "[" .. modname .. "] loaded")
