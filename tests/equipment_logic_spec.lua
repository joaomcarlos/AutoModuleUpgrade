-- Self-check for the equipment grid evaluation. Plain Lua, no Factorio needed.
-- Run from the mod root:
--   lua tests/equipment_logic_spec.lua
-- The game API is stubbed with tables that count how often they are read, so
-- the checks also pin how much API work one evaluation does.

local function proto(width, height, item)
  return {shape = {width = width, height = height}, take_result = {name = item}}
end

prototypes = {
  equipment = {
    ["battery-equipment"] = proto(1, 2, "battery-equipment"),
    ["battery-mk2-equipment"] = proto(1, 2, "battery-mk2-equipment"),
    ["battery-mk3-equipment"] = proto(1, 2, "battery-mk3-equipment"),
    -- Made-up family whose next tier is wider, to exercise the fit check.
    ["shield-equipment"] = proto(1, 1, "shield-equipment"),
    ["shield-mk2-equipment"] = proto(2, 1, "shield-mk2-equipment"),
  },
  item = {},
}
for name in pairs(prototypes.equipment) do prototypes.item[name] = {} end
quality_order = {"normal", "uncommon", "rare", "epic", "legendary"}
quality_index = {normal = 1, uncommon = 2, rare = 3, epic = 4, legendary = 5}

dofile("module_lookups.lua")
dofile("equipment_logic.lua")
build_equipment_lookups()

local reads -- reset by check()

-- Stub LuaEquipment. `shape` goes through __index so reads of it are counted.
local function piece(name, x, y, quality)
  local shape = prototypes.equipment[name].shape
  return setmetatable({
    valid = true,
    name = name,
    quality = {name = quality or "normal"},
    position = {x = x, y = y},
    to_be_removed = false,
  }, {__index = function(_, key)
    if key == "shape" then
      reads.shape = reads.shape + 1
      return shape
    end
  end})
end

-- Stub LuaEquipmentGrid. `equipment` is counted the same way.
local function grid_of(width, height, pieces)
  return setmetatable({valid = true, width = width, height = height}, {__index = function(_, key)
    if key == "equipment" then
      reads.equipment = reads.equipment + 1
      return pieces
    end
  end})
end

-- Stub LuaLogisticNetwork holding `stock` ("item:quality" -> count).
local function network_of(stock)
  local network = {queries = 0}
  function network.get_item_count(id)
    network.queries = network.queries + 1
    return stock[id.name .. ":" .. id.quality] or 0
  end
  return network
end

local function same(actual, expected, what)
  if actual ~= expected then
    error(what .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
  end
end

local checks = 0
local function check(name, fn)
  reads = {equipment = 0, shape = 0}
  local ok, err = pcall(fn)
  if not ok then error(name .. ": " .. tostring(err), 0) end
  checks = checks + 1
end

check("nothing to upgrade builds no occupied map", function()
  local grid = grid_of(4, 4, {
    piece("battery-equipment", 0, 0),
    piece("battery-equipment", 1, 0),
    piece("battery-equipment", 2, 0),
  })
  same(amu_evaluate_equipment_grid(grid, network_of({}), {}, {}), nil, "plan")
  same(reads.equipment, 1, "grid.equipment reads")
  same(reads.shape, 0, "equipment shape reads")
end)

check("picks the highest tier, then the highest quality", function()
  local grid = grid_of(4, 4, {piece("battery-equipment", 0, 0), piece("battery-equipment", 1, 0)})
  local stock = {
    ["battery-mk2-equipment:legendary"] = 1,
    ["battery-mk3-equipment:normal"] = 1,
    ["battery-mk3-equipment:rare"] = 1,
  }
  local reservations = {}
  local plan, info = amu_evaluate_equipment_grid(grid, network_of(stock), reservations, {})
  same(#plan, 2, "plan size")
  same(plan[1].position.x .. "," .. plan[1].position.y, "0,0", "first position")
  same(plan[1].old_name .. " " .. plan[1].old_quality, "battery-equipment normal", "first old")
  same(plan[1].new_name .. " " .. plan[1].new_quality, "battery-mk3-equipment rare", "first new")
  same(plan[1].new_item, "battery-mk3-equipment", "first item")
  -- The rare one is reserved for the first piece, so the second gets the normal one.
  same(plan[2].position.x .. "," .. plan[2].position.y, "1,0", "second position")
  same(plan[2].new_name .. " " .. plan[2].new_quality, "battery-mk3-equipment normal", "second new")
  same(reservations["battery-mk3-equipment:rare"], 1, "rare reserved")
  same(reservations["battery-mk3-equipment:normal"], 1, "normal reserved")
  same(info:match("^equip: ") ~= nil, true, "info prefix")
  -- One read for the evaluation loop plus one occupied map per piece.
  same(reads.equipment, 3, "grid.equipment reads")
end)

check("never lowers quality and skips the same piece at the same quality", function()
  local grid = grid_of(4, 4, {piece("battery-equipment", 0, 0, "rare")})
  local stock = {
    ["battery-equipment:normal"] = 5,
    ["battery-equipment:rare"] = 5,
    ["battery-mk2-equipment:uncommon"] = 5,
  }
  same(amu_evaluate_equipment_grid(grid, network_of(stock), {}, {}), nil, "plan")
  stock["battery-equipment:epic"] = 1
  local plan = amu_evaluate_equipment_grid(grid, network_of(stock), {}, {})
  same(#plan, 1, "plan size")
  same(plan[1].new_name .. " " .. plan[1].new_quality, "battery-equipment epic", "new")
end)

check("rejects a candidate that collides or leaves the grid", function()
  local pieces = {piece("shield-equipment", 0, 0), piece("shield-equipment", 1, 0)}
  local stock = {["shield-mk2-equipment:normal"] = 2, ["shield-mk2-equipment:uncommon"] = 2}
  -- 2x1 grid: the 2x1 mk2 hits the neighbour from (0,0) and leaves the grid from (1,0).
  same(amu_evaluate_equipment_grid(grid_of(2, 1, pieces), network_of(stock), {}, {}), nil, "plan in a 2x1 grid")
  -- Two rejected candidates per piece still build the map once per piece.
  same(reads.equipment, 3, "grid.equipment reads")
  -- 3x1 grid: it fits from (1,0) only.
  local plan = amu_evaluate_equipment_grid(grid_of(3, 1, pieces), network_of(stock), {}, {})
  same(#plan, 1, "plan size in a 3x1 grid")
  same(plan[1].position.x, 1, "upgraded position")
  same(plan[1].new_name .. " " .. plan[1].new_quality, "shield-mk2-equipment uncommon", "new")
end)

check("falls back to a quality upgrade and never plans more than the stock", function()
  local pieces = {piece("shield-equipment", 0, 0), piece("shield-equipment", 1, 0)}
  local stock = {["shield-mk2-equipment:normal"] = 2, ["shield-equipment:uncommon"] = 1}
  local reservations = {}
  local plan = amu_evaluate_equipment_grid(grid_of(2, 1, pieces), network_of(stock), reservations, {})
  same(#plan, 1, "plan size")
  same(plan[1].position.x, 0, "upgraded position")
  same(plan[1].new_name .. " " .. plan[1].new_quality, "shield-equipment uncommon", "new")
  same(reservations["shield-equipment:uncommon"], 1, "uncommon reserved")
  same(reservations["shield-mk2-equipment:normal"], nil, "nothing reserved for the rejected tier")
end)

-- Runs the once-a-second armor sweep for one player wearing `grid` and returns
-- the plan it hands to the apply step (nil when nothing was planned).
local function armor_sweep(grid, network)
  local planned
  local real_apply = amu_apply_equipment_plan
  amu_apply_equipment_plan = function(_, _, plan) planned = plan; return 0, {} end
  amu_scan_equipment_enabled = function() return true end
  defines = {inventory = {character_armor = 1}}
  local character = {
    valid = true, position = {x = 0, y = 0}, force = {},
    get_inventory = function() return {{valid_for_read = true, grid = grid}} end,
    surface = {name = "nauvis", find_logistic_network_by_position = function() return network end},
  }
  game = {connected_players = {{name = "player", force = character.force, character = character}}}
  amu_process_player_equipment()
  amu_apply_equipment_plan = real_apply
  return planned
end

check("armor sweep asks the network once per item and quality", function()
  local network = network_of({})
  local grid = grid_of(4, 4, {
    piece("battery-equipment", 0, 0),
    piece("battery-equipment", 1, 0),
    piece("battery-equipment", 2, 0),
  })
  same(armor_sweep(grid, network), nil, "plan")
  -- mk3 and mk2 at five qualities each, plus the four qualities above normal.
  same(network.queries, 14, "network count queries")
end)

check("armor sweep plans the same with the cache", function()
  local grid = grid_of(4, 4, {piece("battery-equipment", 0, 0), piece("battery-equipment", 1, 0)})
  -- This path passes no reservation ledger, so both pieces plan the one mk2 in
  -- stock, exactly as before the counts were cached.
  local plan = armor_sweep(grid, network_of({["battery-mk2-equipment:normal"] = 1}))
  same(#plan, 2, "plan size")
  same(plan[1].new_name .. " " .. plan[1].new_quality, "battery-mk2-equipment normal", "first new")
  same(plan[2].new_name .. " " .. plan[2].new_quality, "battery-mk2-equipment normal", "second new")
end)

print("equipment_logic_spec: " .. checks .. " checks passed")
