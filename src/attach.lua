-- Player Voxelibre Physics API - attachment mixin (shared by ragdolls and physics props).
--
-- A "slot" is a named point of a body (ragdoll: arm_r, leg_l, head...; prop: top, front...).
-- Attaching fixes only that point; everything else keeps moving by physics.
-- See API.md ("Attaching body parts") for the full option list.

local U, W, api = ...
local A = {}
api._attach = A

local function valid(o) return o ~= nil and o:get_pos() ~= nil end

local function obj_yaw(o)
	if o.is_player and o:is_player() then return o:get_look_horizontal() or 0 end
	return o:get_yaw() or 0
end

local function set_link_index(L, body, index)
	local n = body.n
	local j = math.max(1, math.min(n, math.floor(index)))
	L.ib, L.ib2 = j, j + 1
	L.wt = U.clamp(index - j, 0, 1)
end

local function rehold(att, old_ib, old_ib2)
	local body = att.body
	if not body._hold then return end
	local L = att.L
	if old_ib then body:_unhold(old_ib) body:_unhold(old_ib2) end
	body:_hold(L.ib)
	body:_hold(L.ib2)
end

-- spec.slot_end(self, slot) -> particle index (or nil if unknown slot)
-- spec.slot_joint(self, slot) -> particle index of the joint end (optional, for lock_rotation)
function A.install(Class, spec)
	function Class:attach_part(part, target, opts)
		opts = opts or {}
		local ie = spec.slot_end(self, part)
		if not ie then return nil, "unknown part: " .. tostring(part) end
		self:detach_part(part, "replaced")
		local sys = self.sys
		local att = {part = part, opts = opts, ie = ie}

		if type(target) == "table" and (target.rope or target.body) then
			local body = target.rope or target.body
			att.kind, att.body = "link", body
			local L = {ba = self, bb = body, ia = ie, len = opts.length or 0.06, k = opts.strength or 0.5}
			set_link_index(L, body, target.index or 1)
			L.detach_cb = function(_, reason) self:detach_part(part, reason) end
			att.L = L
			api.add_link(L)
			rehold(att)
		else
			att.target = target
			if type(target) == "function" then att.kind = "func"
			elseif U.is_object(target) then att.kind = "object"
			elseif type(target) == "table" and target.x then att.kind = "point"
			else return nil, "bad target" end
			att.offset = opts.offset
			if opts.lock_rotation and spec.slot_joint then
				att.ij = spec.slot_joint(self, part)
				if att.ij then
					local ex, ey, ez = sys:get_pos(att.ie)
					local jx, jy, jz = sys:get_pos(att.ij)
					local dx, dy, dz, len = U.normalize(ex - jx, ey - jy, ez - jz)
					if opts.direction then
						dx, dy, dz = U.normalize(opts.direction.x, opts.direction.y, opts.direction.z)
					end
					att.dir, att.len = {dx, dy, dz}, len
				end
			end
			if att.kind == "object" and opts.follow_rotation and valid(target) then att.yaw0 = obj_yaw(target) end
			if opts.node then att.node = vector.round(opts.node) att.node_t = 0 end
		end
		self.attachments[part] = att
		sys:wake()
		if att.kind ~= "link" then self:update_attachments(0) end
		return att
	end

	function Class:attach_parts(map, opts)
		local out = {}
		for part, target in pairs(map) do out[part] = self:attach_part(part, target, opts) end
		return out
	end

	function Class:detach_part(part, reason)
		local att = self.attachments[part]
		if not att then return false end
		self.attachments[part] = nil
		local sys = self.sys
		if att.kind == "link" then
			api.remove_link(att.L)
			if att.body._unhold then
				att.body:_unhold(att.L.ib)
				att.body:_unhold(att.L.ib2)
			end
		else
			local throw = att.opts.throw ~= false
			for _, i in ipairs({att.ie, att.ij or att.ie}) do
				if sys:is_pinned(i) then sys:unpin(i, throw) end
				sys:release(i)
			end
		end
		sys:wake()
		if att.opts.on_detach then att.opts.on_detach(self, part, reason or "detached") end
		return true
	end

	function Class:detach_all(reason)
		for part in pairs(self.attachments) do self:detach_part(part, reason) end
	end

	function Class:get_attachment(part) return self.attachments[part] end

	function Class:get_attachments()
		local out = {}
		for part, att in pairs(self.attachments) do out[part] = att end
		return out
	end

	-- Slide a rope attachment along the rope (fractional index) without snapping.
	function Class:retarget_part(part, index)
		local att = self.attachments[part]
		if not att or att.kind ~= "link" then return false end
		local L = att.L
		local o1, o2 = L.ib, L.ib2
		set_link_index(L, att.body, index)
		if L.ib ~= o1 or L.ib2 ~= o2 then rehold(att, o1, o2) end
		return true
	end

	function Class:update_attachments(dt)
		local sys = self.sys
		for part, att in pairs(self.attachments) do
			if att.kind == "link" then
				if att.L.dead or att.body.removed then self:detach_part(part, "target_removed") end
			else
				local tp
				if att.kind == "point" then
					tp = att.target
				elseif att.kind == "object" then
					if valid(att.target) then
						tp = att.target:get_pos()
						if att.offset then
							local o = att.offset
							if att.yaw0 then
								local ox, oy, oz = U.rot_yaw(obj_yaw(att.target), o.x, o.y, o.z)
								o = {x = ox, y = oy, z = oz}
							end
							tp = {x = tp.x + o.x, y = tp.y + o.y, z = tp.z + o.z}
						end
					end
				else
					tp = att.target(self, part, dt)
				end
				if att.node then
					att.node_t = att.node_t + dt
					if att.node_t > 0.5 then
						att.node_t = 0
						if not W.node_info(att.node.x, att.node.y, att.node.z).boxes then tp = nil end
					end
				end
				if not tp then
					self:detach_part(part, "target_lost")
				else
					if att.kind == "point" and att.offset then
						tp = {x = tp.x + att.offset.x, y = tp.y + att.offset.y, z = tp.z + att.offset.z}
					end
					local strength = att.opts.strength or 1
					if att.ij then
						local dx, dy, dz = att.dir[1], att.dir[2], att.dir[3]
						if att.yaw0 then dx, dy, dz = U.rot_yaw(obj_yaw(att.target) - att.yaw0, dx, dy, dz) end
						local jx, jy, jz = tp.x - dx * att.len, tp.y - dy * att.len, tp.z - dz * att.len
						if strength >= 1 then sys:pin(att.ij, jx, jy, jz, dt) else sys:pull(att.ij, jx, jy, jz, strength) end
					end
					if strength >= 1 then
						sys:pin(att.ie, tp.x, tp.y, tp.z, dt)
					else
						sys:pull(att.ie, tp.x, tp.y, tp.z, strength)
					end
				end
			end
		end
	end
end

return A
