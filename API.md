# Player Voxelibre Physics API

API version: `api.version` (currently 4).

Global table: `player_voxelibre_physics_api` (short alias: `pvp_api`).
Add `depends = player_voxelibre_physics_api` (or `optional_depends`) to your `mod.conf`.

Units: **nodes** and **seconds**. Vectors are plain `{x=,y=,z=}` tables.
`player` arguments accept an ObjectRef **or** a player name.

---

## Player ragdoll

| Function | Description |
|---|---|
| `api.start_ragdoll(player, opts)` → `rd` or `nil, err` | Turn a player into a ragdoll. Returns the existing one if already active. |
| `api.stop_ragdoll(player, reason)` → bool | Get the player back up (reason string is passed to stop callbacks, default `"stopped"`). |
| `api.toggle_ragdoll(player, opts)` → bool active, err | Start or stop. |
| `api.is_ragdoll(player)` → bool | |
| `api.get_ragdoll(player)` → `rd` or `nil` | |

`opts` for `start_ragdoll`:

| Field | Meaning |
|---|---|
| `velocity` | Starting velocity. Default: the player's current velocity. |
| `impulse` | Extra velocity added to every particle (a shove). |
| `topple` | Forward lean speed in facing direction at head height. Default: setting `topple_speed` (2.0). `0` = collapse straight down. |
| `duration` | Seconds until the player automatically gets up (reason `"timeout"`). |
| `force` | Detach the player from boats/mounts instead of failing. |
| `on_stop` | `function(rd, reason)` |
| `on_punch` | `function(rd, part, puncher, tflp, caps, dir)` – return `true` to cancel default handling. |
| `on_rightclick` | `function(rd, part, clicker)` |
| `data` | Table, copied to `rd.data` for your own use. |

While ragdolled, the real player is hidden, un-pointable and **attached to an invisible anchor at the ragdoll's head**, so you see the world through the body. Wielditems/attachments are hidden and restored afterwards. Other players punching a body part knocks the body around **and** damages the real player through `player:punch()` (so PvP setting, armor and damage mods apply). Stopping places the player at a free standing spot near the pelvis.
Lethal damage stops the ragdoll first, so death and item drops happen where the body is.

## Clones and free ragdolls

| Function | Description |
|---|---|
| `api.spawn_clone(player, opts)` → `rd` | Ragdoll copy of the player's current skin. `opts`: `pos`, `yaw`, `velocity`, `impulse`, `topple`, `lifetime`, `on_punch`, `on_rightclick`, `data`. Oldest clone is removed when `max_clones` is exceeded. |
| `api.get_clones(player)` → list | |
| `api.remove_clones(player)` → count | |
| `api.spawn_ragdoll(def)` → `rd` | Fully manual ragdoll (corpses, dummies, NPC deaths…). `def`: `pos` (feet, required), `yaw`, `velocity`, `impulse`, `topple`, `textures` = `{skin, armor}`, `owner`, `kind` (`"dummy"` default), `lifetime`, `on_punch`, `on_rightclick`, `on_remove`, `data`. |
| `api.get_all_ragdolls()` → list | |
| `api.get_ragdolls_near(pos, radius)` → list | Ragdolls whose pelvis is within the radius. |
| `api.explode(center, radius, power, opts)` → count | Blast: ragdolls every player in range and shoves every existing ragdoll, linear falloff. `opts`: `duration` (6), `topple`, `upward` (5), `players=false`, `ragdolls=false`. |
| `api.get_player_textures(player)` → `{skin, armor}` | Texture pair to hand to `spawn_ragdoll`. |

## Ragdoll object (`rd`)

Fields: `rd.id`, `rd.kind` (`"player"|"clone"|"dummy"`), `rd.owner` (name or nil), `rd.age`, `rd.data`, `rd.removed`.

| Method | Description |
|---|---|
| `rd:get_pos()` | Pelvis position. |
| `rd:get_part_pos(part)` | `part` ∈ `torso head arm_r arm_l leg_r leg_l`. |
| `rd:get_velocity()` | Pelvis velocity (n/s). |
| `rd:apply_impulse(vec, [part])` | Add a velocity change to the whole body or one part. |
| `rd:set_velocity(vec)` | Set all particle velocities. |
| `rd:teleport(pos)` | Move the body, keeping shape and velocity. |
| `rd:is_asleep()` / `rd:wake()` | Resting bodies sleep to save CPU and are re-checked periodically. |
| `rd:get_owner()` | Player ObjectRef or nil. |
| `rd:get_part_transform(part)` | `{pos=, rotation={x=pitch,y=yaw,z=roll}}` exactly as sent to the entity. |
| `rd:get_part_velocity(part)` / `rd:get_speed()` / `rd:is_grounded()` | |
| `rd:pull_part(part, pos, strength)` | Pull the free end of a part (hand/foot/head top/pelvis) towards `pos` every step (strength 0..1). Grabbing, carrying, dragging. |
| `rd:release_part(part)` / `rd:release_all()` | |
| `rd:freeze([bool])` | Stop simulating (keeps the pose); `rd:freeze(false)` resumes. |
| `rd:set_textures({skin, armor})` | Change the body textures. Player ragdolls follow skin/armor changes automatically. |
| `rd:remove([reason])` | Remove it (player ragdolls: gets the player back up). |
| `rd.sys`, `rd.rig` | The raw particle system / humanoid rig (advanced). |

## Locking players in ragdoll (pranks!)

```lua
api.lock_ragdoll(player_or_name, locked_by_name)  -- ragdolls them (if needed) and they CAN'T get up
api.unlock_ragdoll(player_or_name)                 -- they may get up again (with /ragdoll)
api.is_ragdoll_locked(player_or_name)              -- -> name of whoever locked them, or nil
api.get_locked_players()                           -- -> {name = locked_by}
api.stop_ragdoll(player, reason, force)            -- refused (false, "locked") while locked unless force
```
While locked: `/ragdoll`, `api.stop_ragdoll`, timeouts (`duration`) and the get-up key do nothing. Death still ends the
ragdoll, and the lock is re-applied after respawn / rejoin (it is saved in mod storage).
Commands: `/ragdoll lock [player]`, `/ragdoll unlock [player]`, `/ragdoll locks`. Doing it to *other* players needs the
`ragdoll_admin` (or `server`) privilege. Whoever locked a player (or an admin) can unlock them; a victim can't unlock themselves.

## Attaching body parts (pins, locks, ropes)

Attach the free end of a part (`arm_r arm_l leg_r leg_l head torso` → hand, foot, head top, pelvis) to a point,
node, object, function or rope. **Only that point is fixed**: the rest of the body keeps swinging by physics.
Several parts can be attached at once. Attaching a part that is already attached replaces the old attachment.

```lua
rd:attach_part("arm_r", {x=10, y=5, z=3})                       -- fixed point (hard pin)
rd:attach_part("arm_l", {x=10, y=5, z=3}, {lock_rotation=true})  -- whole arm rigid: it can't rotate
rd:attach_part("leg_r", minetest_object, {offset={x=0,y=1,z=0}, follow_rotation=true})
rd:attach_part("arm_r", function(rd, part, dt) return some_pos end)  -- return nil to detach
rd:attach_part("arm_r", {rope=rope, index=4.5}, {strength=0.5})  -- hang on a rope, two-way
rd:attach_parts({arm_r = pos1, arm_l = pos2})                   -- several at once
rd:detach_part("arm_r"); rd:detach_all()
rd:retarget_part("arm_r", 3.2)                                  -- slide along the rope (no snapping)
rd:get_attachment(part); rd:get_attachments()
```

`opts`: `strength` (1 = hard pin; <1 soft spring; for rope links the stiffness, default 0.5), `lock_rotation`,
`direction` (locked orientation, default current), `follow_rotation` (rotate offset/orientation with an object's yaw),
`offset`, `node` (node position: auto-detach when it stops being solid), `length` (rope: max hand distance, 0.06),
`throw` (keep the velocity on release, default true), `on_detach = function(rd, part, reason)`.
Detach reasons include `"detached"`, `"replaced"`, `"target_lost"`, `"target_removed"`, `"node_removed"`, `"rope_shortened"`, `"removed"`.

Raw system versions: `sys:pin(i,x,y,z,dt)` / `sys:unpin(i, keep_velocity)`, `sys:pull(...)`, and
`api.add_link{ba=bodyA, ia=, bb=bodyB, ib=, ib2=, wt=, len=, k=}` (two-way link between physics bodies).

## Dragging

Built in: **hold right-click** on a ragdoll body part (clone, corpse, ragdolled player) and it follows where you look;
release to throw it. A quick click stays a click. Items in the group `pvp_no_drag` disable it while wielded.
`api.start_drag(player, rd, part, dist)`, `api.stop_drag(player)`, `api.get_drag(player)`,
`api.register_can_drag(function(player, rd, part) return false end)`. Settings: `drag`, `drag_players`, `drag_delay`, `drag_range`, `drag_strength`.

## Ropes

```lua
local rope = api.create_rope({
  pos = {x=0,y=10,z=0},          -- anchor of the first particle
  segments = 8, segment_length = 0.5,
  direction = {x=0,y=-1,z=0},    -- initial direction (hangs down)
  end_pos = nil,                 -- set it to anchor the far end too (bridge / clothesline, with `slack`)
  anchored = true,               -- false = free-falling rope
  lifetime = nil, texture = "pvp_rope.png",
  on_punch = function(rope, seg, puncher, tflp, caps, dir) end,   -- return true to cancel the default shove
  on_rightclick = function(rope, seg, clicker) end,
  on_remove = function(rope, reason) end, data = {},
})
```
| Method | |
|---|---|
| `rope:add_segment()` / `rope:remove_segment()` | Grow / shrink at the free end (things attached to a removed particle let go). |
| `rope:get_particle_pos(i)`, `rope:get_point(f)` | Particle / fractional point (index 1 = anchor … `n+1` = free end). |
| `rope:nearest_particle(pos, max)` / `rope:nearest_point(pos, max)` | → index, distance (, pos). `nearest_point` returns a fractional index. |
| `rope:apply_impulse(vec, [index])` | Shove one particle or the whole rope. |
| `rope:set_anchor(pos)` / `rope:release_anchor()` | Move or drop the anchor. |
| `rope:remove([reason])`, `rope:is_asleep()`, `rope:wake()` | |
| `rope.n`, `rope.L`, `rope.sys`, `rope.data` | Segment count, segment length, raw system, your storage. |

**Look of a rope** (everybody sees it, it is plain entity properties):
`style = {color = "red" | "#ff8800", visible = true|false, thickness = 0.3..4, glow = 0..14, texture = "..."}` in `create_rope`,
or `rope:set_style(style)` live, `rope:get_style()`. `owner = player` makes a rope use that player's saved style
(`api.get_player_rope_style(player)` / `api.set_player_rope_style(player, style)`; commands `/ropestyle`, `/ropecolor`).
Invisible ropes are drawn for nobody (and can't be pointed at) but still collide, swing and carry weight.
`api.parse_color("pink")` → `"#ff70b0"`, `api.rope_colors` lists the names.

**Ends that follow things:**
`rope:attach_end("start"|"end", target, opts)` with target = point | ObjectRef (`opts.offset`) | `function(rope, which, dt)`;
`rope:detach_end(which)`. Leashes, grappling hooks, ropes hanging from a moving thing.

`api.get_all_ropes()`, `api.get_ropes_near(pos, radius)`, `api.register_on_rope_created(fn)`.
Ropes collide with nodes, sleep when idle, and can carry ragdolls: attach hands with `{rope=rope,index=f}` and the
body's weight pulls on the rope (two-way coupling, stepped together). Model: cylinder `pvp_rope_segment.obj` (10 sides, twisted strand texture).
Ropes are not saved by the API – the examples mod shows how to persist them.

## Animals, mobs, anything: physics bodies and ropes

```lua
local pb = api.ragdoll_object(entity, {duration = nil, impulse = vec, hit_force = 1})  -- mob tumbles like a ragdoll
pb:apply_impulse(vec); pb:get_pos(); pb:get_velocity(); pb:release()                    -- release: AI back on, mob stands up
api.get_object_body(entity)        -- the body controlling it, or nil
api.freeze_object(entity) / api.unfreeze_object(entity) / api.is_object_frozen(entity)   -- just switch the AI off/on

local h = api.attach_object(entity, rope, 4.5, {offset = {x=0,y=-0.6,z=0}})   -- kinematic: rides the rope point
h:set_index(6); h:release()
```
While controlled, the entity's own `on_step` (AI) is overridden on that instance and restored on release; punches still go
through the entity's own damage code and also shove the body. Prop bodies have slots for attachments:
`top bottom front back right left` (`pb:attach_part("top", {rope = rope, index = 3})`, same options as ragdolls).
For a player, `api.ragdoll_object(player)` simply calls `api.start_ragdoll`.

### Put anything on a rope in one call
```lua
api.hang_on_rope(target, rope, index, opts) -> handle {kind=, release=function}
```
`target`: a player (becomes a ragdoll, hangs by both hands), a ragdoll `rd` (clone, corpse...), or any entity.
`opts.mode = "physics"` (default: a swinging body tied by its back, two-way with the rope) or `"kinematic"` (rides the rope point).

## Hiding players (usable on its own)

```lua
api.hide_player(player, "my_mod:reason")   -- model, armor, wielditem, nametag, hitbox
api.show_player(player, "my_mod:reason")   -- shown again once *all* reasons are released
api.is_player_hidden(player)
api.get_real_textures(player)              -- real skin/armor even while hidden
```
`is_visible=false` alone doesn't reliably hide a player model (other mods keep re-applying textures/size), so this
blanks textures, zeroes the visual size, hides nametag/minimap/hitbox/attached entities **and re-enforces it every
server step**. The real values are remembered and restored (including a skin changed while hidden).

## Callbacks

```lua
api.register_on_ragdoll_start(function(player, rd) end)
api.register_on_ragdoll_stop(function(player_or_nil, rd, reason) end)  -- reasons: stopped, command, timeout, death, left, removed, replaced, shutdown
api.register_on_ragdoll_punch(function(rd, part, puncher, tflp, caps, dir) return true end) -- true = cancel
api.register_on_ragdoll_impact(function(rd, speed, particle_index) end)  -- every ground hit, speed in n/s
api.register_can_ragdoll(function(player, opts) return false end)       -- veto: false or a reason string refuses
```

## Raw physics (use it for your own things)

```lua
local sys = api.Sim.new({gravity = 9.81, iterations = 8, friction = 7, restitution = 0.15,
                         air_drag = 0.12, allow_sleep = true})
local a = sys:add_particle(x, y, z, radius, inverse_mass)
local b = sys:add_particle(x, y + 1, z, 0.1, 1)
sys:add_distance(a, b)                 -- keep current distance; also (a, b, len, "min"|"max")
sys:add_sample(a, b, 0.5, 0.1)         -- extra collision sphere on the segment a-b
sys:add_limit(function(sys, h) end)    -- custom constraint, called every solver iteration
sys:pull(a, x, y, z, 0.3)              -- drag a particle towards a point each step; sys:release(a)
sys:set_velocity(a, 0, 5, 0); sys:add_velocity(b, 1, 0, 0)
-- every server step:
api.world.clear_cache()                -- once per step (the mod does this itself)
sys:step(dtime)
local x, y, z = sys:get_pos(a)
```
Particles collide with every walkable node (nodebox/collision boxes honoured) and feel water/lava drag.
`api.world.push_out_sphere(x,y,z,r)`, `api.world.aabb_blocked(...)`, `api.world.liquid_at(x,y,z)` are exposed too.
`api.rig` (`Rig.new(sys, x, y, z, yaw)`) builds the humanoid skeleton in any system and `rig:transforms()` returns `part → {x,y,z,pitch,yaw,roll}` ready for `set_pos` / `set_rotation`.
`api.util` has the math (`basis_from_euler`, `euler_from_basis`, …).

## Entities / models

Six body-part entities (plus `rope_segment` and `anchor`) `player_voxelibre_physics_api:part_<name>` use `models/pvp_part_<name>.obj` (static, un-animated, cape and elytra removed, pivot at the joint, same UV layout / 2 texture slots as VoxeLibre's `mcl_armor_character.b3d`). Slot 1 = skin, slot 2 = armor. Regenerate with `tools/split_model.py`.
