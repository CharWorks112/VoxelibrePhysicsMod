-- Player Voxelibre Physics API - put ANYTHING on a rope.
--
--   api.hang_on_rope(target, rope, index, opts)
--
-- target can be a player, a ragdoll (rd), or any entity (animals / mobs).
--   player  -> becomes a ragdoll and hangs by both hands
--   rd      -> hangs by both hands (clones, corpses, ragdolled players)
--   entity  -> opts.mode = "physics" (default): becomes a swinging physics body tied by its back
--              opts.mode = "kinematic": simply rides the rope point (no swinging)
-- opts: strength (0.5), on_detach = function(target, reason)
-- Returns a handle {kind=, rd= or body= or rider=, release = function(handle)} or nil, err.

local U, api = ...

local function forward_yaw_of(rd)
	local _, _, _, _, _, _, fx, _, fz = rd.rig:torso_frame()
	return U.atan2(-fx, fz)
end

local function hang_ragdoll(rd, rope, index, opts)
	index = math.max(1.5, math.min(rope.n + 1, index or rope:nearest_point(rd:get_pos(), 99) or 1.5))
	local pt = rope:get_point(index)
	local yaw = forward_yaw_of(rd)
	local dx, dz = U.yaw_to_dir(yaw)
	-- hands at the rope point, body hanging below, facing the rope
	rd:teleport({x = pt.x - dx * 0.3, y = pt.y - 1.72 + 0.675, z = pt.z - dz * 0.3})
	rd.rig:pose_arms_up()
	rd:set_velocity({x = 0, y = 0, z = 0})
	local o = {strength = opts.strength or 0.5, length = 0.05, on_detach = opts.on_detach_part}
	rd:attach_part("arm_r", {rope = rope, index = index}, o)
	rd:attach_part("arm_l", {rope = rope, index = index}, o)
	local h = {kind = "ragdoll", rd = rd, rope = rope, index = index}
	function h:release(reason)
		if not self.rd.removed then
			self.rd:detach_part("arm_r", reason)
			self.rd:detach_part("arm_l", reason)
		end
	end
	return h
end

function api.hang_on_rope(target, rope, index, opts)
	opts = opts or {}
	if rope.removed then return nil, "rope removed" end

	-- ragdoll object (clone / corpse / player ragdoll)
	if type(target) == "table" and target.rig and target.attach_part then
		return hang_ragdoll(target, rope, index, opts)
	end

	-- player (name or ObjectRef)
	if type(target) == "string" then target = core.get_player_by_name(target) end
	if not target then return nil, "no such target" end
	if target.is_player and target:is_player() then
		local rd = api.get_ragdoll(target)
		if not rd then
			local err
			rd, err = api.start_ragdoll(target, {topple = 0, force = opts.force})
			if not rd then return nil, err end
		end
		if not index then
			index = rope:nearest_point(vector.add(target:get_pos(), {x = 0, y = 1.3, z = 0}), 99)
		end
		return hang_ragdoll(rd, rope, index, opts)
	end

	-- any other entity
	index = math.max(1, math.min(rope.n + 1, index or rope:nearest_point(target:get_pos(), 99) or 1))
	if opts.mode == "kinematic" then
		local h, err = api.attach_object(target, rope, index, {offset = opts.offset,
			on_release = function(_, r) if opts.on_detach then opts.on_detach(target, r) end end})
		if not h then return nil, err end
		return {kind = "rider", rider = h, rope = rope, index = index,
			release = function(self, reason) h:release(reason) end}
	end
	local pb, err = api.ragdoll_object(target, {
		on_release = function(_, r) if opts.on_detach then opts.on_detach(target, r) end end})
	if not pb then return nil, err end
	-- put the body so that its top is at the rope point
	local pt = rope:get_point(index)
	local c = pb:get_pos()
	local top = pb.sys.Y[pb.idx.U1]
	local dy = pt.y - top
	for _, i in pairs(pb.idx) do
		local x, y, z = pb.sys:get_pos(i)
		pb.sys:set_pos(i, x + (pt.x - c.x), y + dy, z + (pt.z - c.z), true)
	end
	pb:attach_part("top", {rope = rope, index = index}, {strength = opts.strength or 0.5, length = 0.08})
	return {kind = "body", body = pb, rope = rope, index = index,
		release = function(self, reason) pb:release(reason) end}
end
