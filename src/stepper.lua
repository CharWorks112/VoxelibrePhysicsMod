-- Player Voxelibre Physics API - steps every physics body once per server step.
-- Bodies (ragdolls, ropes, your own) that are connected by links are stepped
-- together as an "island" so forces go both ways (a hanging body pulls on the rope).
--
-- A body is any table with:  sys (a Sim system), removed (bool),
--   body:pre(dt)  -> true if it wants physics this step
--   body:post(dt, stepped)

local U, W, Sim, api = ...

local bodies = {}   -- set
local links = {}    -- set of link tables {sa,ia,sb,ib,ib2,wt,len,k, ba, bb}

function api.register_body(b) bodies[b] = true end
function api.unregister_body(b) bodies[b] = nil end

-- body-to-body link (see Sim): L needs ba/bb (bodies) plus the Sim fields (sa,sb set from bodies)
function api.add_link(L)
	L.sa, L.sb = L.ba.sys, L.bb.sys
	links[L] = true
	return L
end

function api.remove_link(L)
	L.dead = true
	links[L] = nil
end

function api.get_links() return links end

local function solo_step(b, dt)
	local sys = b.sys
	if sys.asleep then
		b.probe_t = (b.probe_t or 0) + dt
		if b.probe_t >= 0.6 then
			b.probe_t = 0
			sys:probe()
		end
		if sys.asleep then return false end
	end
	sys:step(dt)
	return true
end

core.register_globalstep(function(dt)
	W.clear_cache()
	local list = {}
	for b in pairs(bodies) do list[#list + 1] = b end

	local want = {}
	for _, b in ipairs(list) do
		if not b.removed then want[b] = b:pre(dt) end
	end

	-- adjacency through live links
	local adj = {}
	for L in pairs(links) do
		if L.ba.removed or L.bb.removed then
			L.dead = true
			links[L] = nil
		else
			adj[L.ba] = adj[L.ba] or {}
			adj[L.bb] = adj[L.bb] or {}
			table.insert(adj[L.ba], L)
			table.insert(adj[L.bb], L)
		end
	end

	local done, stepped = {}, {}
	for _, b in ipairs(list) do
		if not b.removed and not done[b] then
			if adj[b] then
				local island, ilinks, seenL, queue = {}, {}, {}, {b}
				done[b] = true
				while #queue > 0 do
					local cur = table.remove(queue)
					island[#island + 1] = cur
					for _, L in ipairs(adj[cur]) do
						if not seenL[L] then
							seenL[L] = true
							ilinks[#ilinks + 1] = L
						end
						for _, other in ipairs({L.ba, L.bb}) do
							if not done[other] then
								done[other] = true
								queue[#queue + 1] = other
							end
						end
					end
				end
				local systems = {}
				for _, ib in ipairs(island) do
					systems[#systems + 1] = ib.sys
					stepped[ib] = true
				end
				Sim.step_group(systems, ilinks, dt)
			else
				done[b] = true
				if want[b] then stepped[b] = solo_step(b, dt) end
			end
		end
	end

	for _, b in ipairs(list) do
		if not b.removed then b:post(dt, stepped[b] or false) end
	end
end)
