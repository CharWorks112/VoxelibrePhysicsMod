-- Player Voxelibre Physics API - entity definitions (one per body part + camera anchor)

local U, Rig, modpath, modname = ...
local E = {}

local PART_DATA = assert(loadfile(modpath .. "/src/part_data.lua"))()

function E.part_entity_name(part) return modname .. ":part_" .. part end
E.anchor_name = modname .. ":anchor"

for _, part in ipairs(Rig.PARTS) do
	local box = PART_DATA[part]
	core.register_entity(E.part_entity_name(part), {
		initial_properties = {
			visual = "mesh",
			mesh = "pvp_part_" .. part .. ".obj",
			textures = {"pvp_blank.png", "pvp_blank.png"},
			visual_size = {x = 1, y = 1, z = 1},
			physical = false,
			collide_with_objects = false,
			collisionbox = {0, 0, 0, 0, 0, 0},
			selectionbox = {box[1], box[2], box[3], box[4], box[5], box[6], rotate = true},
			pointable = true,
			static_save = false,
			use_texture_alpha = true,
			backface_culling = true,
			shaded = true,
		},
		_part = part,
		_age = 0,

		on_step = function(self, dtime)
			self._age = self._age + dtime
			local rd = self._rd
			-- orphaned (ragdoll gone): clean up
			if (not rd or rd.removed) and self._age > 1 then
				self.object:remove()
			end
		end,

		on_punch = function(self, puncher, tflp, caps, dir)
			local rd = self._rd
			if rd and not rd.removed then
				rd:handle_punch(self._part, puncher, tflp, caps, dir)
			end
			return true -- never damage the entity itself
		end,

		on_rightclick = function(self, clicker)
			local rd = self._rd
			if rd and not rd.removed then rd:handle_rightclick(self._part, clicker) end
		end,

		get_staticdata = function() return "" end,
	})
end

-- Rope segment (cylinder). One entity per rope segment, driven by api.create_rope().
core.register_entity(modname .. ":rope_segment", {
	initial_properties = {
		visual = "mesh",
		mesh = "pvp_rope_segment.obj",
		textures = {"pvp_rope.png"},
		visual_size = {x = 1, y = 1, z = 1},
		physical = false,
		collide_with_objects = false,
		collisionbox = {0, 0, 0, 0, 0, 0},
		selectionbox = {-0.1, 0, -0.1, 0.1, 0.5, 0.1, rotate = true},
		pointable = true,
		static_save = false,
		backface_culling = true,
		shaded = true,
	},
	_age = 0,
	on_step = function(self, dtime)
		self._age = self._age + dtime
		local rp = self._rope
		if (not rp or rp.removed) and self._age > 1 then self.object:remove() end
	end,
	on_punch = function(self, puncher, tflp, caps, dir)
		local rp = self._rope
		if rp and not rp.removed then rp:handle_punch(self._seg, puncher, tflp, caps, dir) end
		return true
	end,
	on_rightclick = function(self, clicker)
		local rp = self._rope
		if rp and not rp.removed then rp:handle_rightclick(self._seg, clicker) end
	end,
	get_staticdata = function() return "" end,
})

-- Invisible entity the ragdolled player is attached to (acts as the camera).
core.register_entity(E.anchor_name, {
	initial_properties = {
		visual = "sprite",
		textures = {"pvp_blank.png"},
		physical = false,
		pointable = false,
		is_visible = false,
		static_save = false,
		collisionbox = {0, 0, 0, 0, 0, 0},
	},
	_age = 0,
	on_step = function(self, dtime)
		self._age = self._age + dtime
		local rd = self._rd
		if (not rd or rd.removed) and self._age > 1 then self.object:remove() end
	end,
	get_staticdata = function() return "" end,
})

return E
