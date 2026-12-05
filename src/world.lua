-- Player Voxelibre Physics API - world queries (node collision for particles)

local U = ...
local W = {}

local floor, sqrt = math.floor, math.sqrt
local get_node = core.get_node
local hash = core.hash_node_position
local registered = core.registered_nodes

local FULL = {{-0.5, -0.5, -0.5, 0.5, 0.5, 0.5}}

local cache = {}

-- Called once per server step: node info is cached in between.
function W.clear_cache()
	cache = {}
end

local function node_info(ix, iy, iz)
	local pos = {x = ix, y = iy, z = iz}
	local h = hash(pos)
	local info = cache[h]
	if info then return info end

	local node = get_node(pos)
	local name = node.name
	local def = registered[name]
	local boxes, liquid = false, 0

	if name == "ignore" or not def then
		boxes = FULL -- unloaded/unknown: solid, so nothing falls out of the world
	elseif def.walkable == false then
		boxes = false
	elseif def.collision_box or def.node_box or def.drawtype == "mesh" then
		boxes = FULL
		if core.get_node_boxes then
			local ok, list = pcall(core.get_node_boxes, "collision_box", pos, node)
			if ok and list then
				boxes = #list > 0 and list or false
			end
		end
	else
		boxes = FULL
	end

	if def and def.liquidtype and def.liquidtype ~= "none" then
		if def.groups and (def.groups.lava or 0) > 0 then liquid = 2 else liquid = 1 end
	end

	info = {boxes = boxes, liquid = liquid}
	cache[h] = info
	return info
end
W.node_info = node_info

-- 0 = none, 1 = water-like, 2 = lava-like
function W.liquid_at(x, y, z)
	return node_info(floor(x + 0.5), floor(y + 0.5), floor(z + 0.5)).liquid
end

-- Does an axis aligned box (world coords) intersect any solid node box?
function W.aabb_blocked(x1, y1, z1, x2, y2, z2)
	for ix = floor(x1 + 0.5), floor(x2 + 0.5) do
		for iy = floor(y1 + 0.5), floor(y2 + 0.5) do
			for iz = floor(z1 + 0.5), floor(z2 + 0.5) do
				local boxes = node_info(ix, iy, iz).boxes
				if boxes then
					for bi = 1, #boxes do
						local b = boxes[bi]
						if x2 > ix + b[1] and x1 < ix + b[4]
								and y2 > iy + b[2] and y1 < iy + b[5]
								and z2 > iz + b[3] and z1 < iz + b[6] then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

-- Push a sphere (x,y,z,r) out of every solid node box it overlaps.
-- Returns hit, x, y, z (new centre), nx, ny, nz (normalised accumulated contact normal)
function W.push_out_sphere(x, y, z, r)
	local hit = false
	local anx, any, anz = 0, 0, 0
	for _ = 1, 4 do
		local bestpen, bnx, bny, bnz = 0, 0, 0, 0
		for ix = floor(x - r + 0.5), floor(x + r + 0.5) do
			for iy = floor(y - r + 0.5), floor(y + r + 0.5) do
				for iz = floor(z - r + 0.5), floor(z + r + 0.5) do
					local boxes = node_info(ix, iy, iz).boxes
					if boxes then
						for bi = 1, #boxes do
							local b = boxes[bi]
							local x1, y1, z1 = ix + b[1], iy + b[2], iz + b[3]
							local x2, y2, z2 = ix + b[4], iy + b[5], iz + b[6]
							local cx = x < x1 and x1 or (x > x2 and x2 or x)
							local cy = y < y1 and y1 or (y > y2 and y2 or y)
							local cz = z < z1 and z1 or (z > z2 and z2 or z)
							local dx, dy, dz = x - cx, y - cy, z - cz
							local d2 = dx * dx + dy * dy + dz * dz
							if d2 < r * r then
								local pen, nx, ny, nz
								if d2 > 1e-10 then
									local d = sqrt(d2)
									pen = r - d
									nx, ny, nz = dx / d, dy / d, dz / d
								else
									-- centre inside the box: leave through the nearest face
									local m, ax, sgn = x - x1, 1, -1
									local t = x2 - x
									if t < m then m, ax, sgn = t, 1, 1 end
									t = y - y1
									if t < m then m, ax, sgn = t, 2, -1 end
									t = y2 - y
									if t < m then m, ax, sgn = t, 2, 1 end
									t = z - z1
									if t < m then m, ax, sgn = t, 3, -1 end
									t = z2 - z
									if t < m then m, ax, sgn = t, 3, 1 end
									pen = r + m
									nx, ny, nz = 0, 0, 0
									if ax == 1 then nx = sgn elseif ax == 2 then ny = sgn else nz = sgn end
								end
								if pen > bestpen then
									bestpen, bnx, bny, bnz = pen, nx, ny, nz
								end
							end
						end
					end
				end
			end
		end
		if bestpen <= 0 then break end
		x, y, z = x + bnx * bestpen, y + bny * bestpen, z + bnz * bestpen
		anx, any, anz = anx + bnx, any + bny, anz + bnz
		hit = true
	end
	if hit then anx, any, anz = U.normalize(anx, any, anz) end
	return hit, x, y, z, anx, any, anz
end

return W
