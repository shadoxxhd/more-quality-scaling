local name_lookup = nil
local qname = nil

local qualities = nil

local mqsForward = prototypes["mod_data"]["mqs-forward"].data
local mqsReverse = prototypes["mod_data"]["mqs-reverse"].data

-- 1s delay seems to work well
local delayedPlacement = {
  ["transport-belt"] = 60,
  ["underground-belt"] = 60
}

local TRAINS = {
  ["locomotive"] = true,
  ["cargo-wagon"] = true,
  ["fluid-wagon"] = true,
  ["artillery-wagon"] = true
}

-- SECTION code taken from train-upgrader mod
local carriage_inventories = {
  defines.inventory.fuel,
  defines.inventory.burnt_result,
  defines.inventory.cargo_wagon,
  defines.inventory.artillery_wagon_ammo
}

-- actually currently unused, but might be needed later
---- tablemap: additional functions to allow indexing by 1-shallow table equality
--
---- returns actual key for shallow-equality class of table
--local function tablemap_get(tbl, key)
--  for i, j in pairs(tbl) do
--    if type(i) == "table" then
--      local e = true
--      for k, l in pairs(i) do
--        if l ~= key[k] then e = false end
--      end
--      if e then return i end
--    end
--  end
--end


local function car_inv(car, typ)
  local inv = car.get_inventory(typ)
  if ((inv == nil) or (not inv.valid)) then return nil end
  return inv
end

function record_inventory(car)
  local contents = nil
  for _, inv_type in pairs(carriage_inventories) do
    local inv = car_inv(car, inv_type)
    if (inv ~= nil) then
      local entry = { slots = #inv }
      if (inv.supports_bar()) then
        entry.bar = inv.get_bar() -- uint
        if (entry.bar > entry.slots) then
          entry.bar = nil
        end
      end
      if (inv.is_filtered()) then
        entry.filters = { }
        --local bar_filtered = false
        for i = 1, entry.slots do
          entry.filters[i] = inv.get_filter(i) -- ItemFilter instead of string
          --if i > entry.bar and entry.filters[i] then bar_filtered = true end -- doesn't matter since bar isn't scaled anyway, so no unwanted loading can occur from not extending filters
        end
      end
      if (not inv.is_empty() or entry.bar or entry.filtered) then
        if (contents == nil) then contents = { } end
        entry.contents = inv.get_contents() -- array[ItemWithQualityCounts] instead of string -> count
        contents[inv_type] = entry
      end
    end
  end
  return contents
end

function restore_inventory(car, contents)
  if (contents == nil) then return end
  local remaining = {}
  for inv_type, entry in pairs(contents) do
    local inv = car.get_inventory(inv_type)
    if ((inv ~= nil) and inv.valid) then
      local slots = #inv
      if (inv.supports_bar() and entry.bar ~= nil and
          (entry.bar < slots)) then
        inv.set_bar(entry.bar)
        slots = entry.bar
      end

      if (inv.supports_filters() and entry.filters ~= nil) then
        if (slots == entry.slots or (entry.bar and entry.bar <= slots)) then
          local sl = math.min(entry.bar or entry.slots, entry.slots)
          for i = 1, sl do
            inv.set_filter(i, entry.filters[i])
          end
        else
          -- seems to match filter fractions - probably useful...
          -- TODO: add detection for column-ordered filters (simply extend/contract vertically, instead of reordering)
          local totals = { }
          local different = 0
          for i = 1, entry.slots do
            local filter = entry.filters[i]
            if (filter == nil) then filter = "" else
              filter = filter.comparator.."\\"..filter.name.."\\"..filter.quality
            end
            if (totals[filter] == nil) then
              totals[filter] = 1
              different = different + 1
            else
              totals[filter] = totals[filter] + 1
            end
          end
          
          local oldslots = math.min(entry.bar or entry.slots, entry.slots)
          local newslots = slots
          local current = 1
          for filter, count in pairs(totals) do
            local num = 1
            if (oldslots > 0) then
              local fraction = (newslots * count) / oldslots -- desired slot count
              num = math.max(1, math.floor(fraction + 0.5)) -- round, but attempt to not eradicate type
            end
            local last = current + num - 1
            if (last > slots) then
              last = slots
            end
            if (filter ~= "" and last >= current) then
              local comp, name, qual = string.match(filter,"([^\\]+)\\([^\\]+)\\([^\\]+)")
              filter = {comparator=comp, name=name, quality=qual}
              for i = current, last do
                inv.set_filter(i, filter)
              end
            end
            current = last + 1
            oldslots = oldslots - count
            newslots = newslots - num
          end
        end
      end

      for _, entry in pairs(entry.contents) do
        local inserted = inv.insert({name=entry.name, count=entry.count, quality = entry.quality})
        if entry.count > inserted then
          entry.count = entry.count - inserted
          table.insert(remaining, entry)
        end
        --local rem = entry.count - inserted
        --if (rem > 0) then
        --  key = tablemap_get(remaining, {name=entry.name, quality=entry.quality}) or {name=entry.name, quality=entry.quality}
        --  remaining[key] = (remaining[key] or 0) + rem
        --end

        --entry.contents[itemname] = remaining
      end
    end
  end
  return remaining
end

function record_grid(grid)
  -- todo: record grid ghosts?
  if ((grid == nil) or (not grid.valid)) then return nil end
  if (grid.count() < 1) then return nil end
  local contents = { }
  local num = 0
  for _, eq in pairs(grid.equipment) do
    if (eq.valid) then
      num = num + 1
      local entry = { name = eq.name,
          position = eq.position, proto = eq.prototype}
      if ((eq.burner ~= nil) and eq.burner.valid) then
        if ((eq.burner.inventory ~= nil) and eq.burner.inventory.valid) then
          entry.fuel = eq.burner.inventory.get_contents()
        end
        if ((eq.burner.burnt_result_inventory ~= nil) and
            eq.burner.burnt_result_inventory.valid) then
          entry.burnt = eq.burner.burnt_result_inventory.get_contents()
        end
      end
      contents[num] = entry
    end
  end
  return contents
end

function restore_grid(grid, contents)
  if (contents == nil) then return false end
  if ((grid == nil) or (not grid.valid)) then return false end
  local ret = false
  for _, eq in pairs(contents) do
    local neweq = grid.put{ name = eq.name, position = eq.position }
    if (neweq ~= nil) then
      ret = true
      if ((neweq.burner ~= nil) and neweq.burner.valid) then
        local burn = neweq.burner
        if ((eq.fuel ~= nil) and (burn.inventory ~= nil) and
            burn.inventory.valid) then
          for itemname, amount in pairs(eq.fuel) do
            burn.inventory.insert({name=itemname, count=amount})
          end
        end
        if ((eq.burnt ~= nil) and (burn.burnt_result_inventory ~= nil) and
            burn.burnt_result_inventory.valid) then
          for itemname, amount in pairs(eq.burnt) do
            burn.burnt_result_inventory.insert({name=itemname, count=amount})
          end
        end
      end
    end
  end
  -- TODO: return surplus equipment and 
  return ret
end

-- END SECTION

local function on_tick()
  --if not storage.delay then
  --  script.on_nth_tick(10, nil)
  --  return
  --end
  local delay = storage.delayed or {}
  if storage.paused then return end -- debug
  for dt, arr in pairs(delay) do
    if 10*dt < game.tick then
      -- process this array
      for _,data in pairs(arr) do
        on_built(data, true)
      end
      delay[dt] = nil
    end
  end
  if not next(delay) then
    storage.ticking = false
    script.on_nth_tick(10, nil)
  end
end

local function delayed(data, delay)
  if not storage.delayed then
    storage.delayed = {}
  end
  local delayed = storage.delayed
  local dtick = math.ceil((game.tick + delay)/10)
  if not delayed[dtick] then
    delayed[dtick] = {}
  end
  table.insert(delayed[dtick], data)
  if not storage.ticking then
    storage.ticking = true
    script.on_nth_tick(10, on_tick)
  end
end


local function check_entity(entity_name)
    if name_lookup[entity_name] ~= nil then return name_lookup[entity_name] end
    if prototypes.entity[qname.."-"..entity_name] then
      name_lookup[entity_name] = entity_name
    else
      local a, b = string.match(entity_name, "^([^%-]+)%-(.*)$")
      if a and b and qualities[a] and prototypes.entity[b] then
        -- quality entity was placed
        name_lookup[entity_name] = b
      else
        name_lookup[entity_name] = false
      end
    end
    return name_lookup[entity_name]
end

on_built = function(data, now)
    local entity = data.entity
    --storage.last = entity -- debug
    if not entity.valid then return end
    --if entity.quality.level == 0 then return end
    --if not check_entity(entity.name, entity.quality.name) then return end
    local base = check_entity(entity.name)
    if not base then return end

    local name = (entity.quality.level == 0 and "" or entity.quality.name .. "-") .. base
    if name == entity.name then return end
    local surface = entity.surface
    local info = {
        name = name,
        position = entity.position,
        quality = entity.quality,
        force = entity.force,
        fast_replace = true,
        --player = entity.last_user, -- required for "spill=false" to work
        orientation = entity.orientation, -- rolling stock
        color = entity.color, -- rolling stock
        direction = entity.direction, -- buildings
        raise_built = true,
        spill = false,
        type = (entity.type == "loader" or entity.type == "loader-1x1") and entity.loader_type or entity.type == "underground-belt" and entity.belt_to_ground_type or nil, -- underground belt or loader
        --filters = (entity.type == "loader" or entity.type == "loader-1x1") and entity.filters or nil, -- loader

    }
    if TRAINS[entity.type] then
        -- mobile entities -> fast replace wont work
        -- store relevant info (commented out: not relevant for newly placed entities)
        local sched = nil
        local manual = nil
        if entity.train then
            sched = entity.train.schedule
            manual = entity.train.manual_mode
        end
        local inv = record_inventory(entity) -- possible blueprinted filters
        local grid = record_grid(entity.grid)
        --local fluid = entity.type == "fluid-wagon" and entity.get_fluid_contents() or nil
        --local burner = nil
        --if entity.burner and entity.burner.valid then
        --    burner = {entity.burner.currently_burning, entity.burner.remaining_burning_fuel}
        --end

        entity.destroy({raise_destroy=true})
        local ne = surface.create_entity(info)
        -- restore properties (commented out: not relevant for newly placed entities)
        --if fluid then
        --    for name, amount in pairs(fluid) do ne.insert_fluid({name=name,amount=amount}) end
        --end
        local surplus = restore_inventory(ne, inv)
        for _, entry in pairs(surplus or {}) do
          entity.surface.spill_item_stack({position=info.position, stack=entry, drop_full_stack=true, enable_looted=true, force=info.force})
        end
        restore_grid(ne.grid, grid)
        --if ne.burner and ne.burner.valid and ne.burner.fuel_categories[burner[1].fuel_category] then
        --    ne.burner.currently_burning = burner[1]
        --    ne.burner.remaining_burning_fuel = burner[2]
        --end
        if ne.train and ne.train.manual_mode ~= nil then
            ne.train.schedule = sched
            ne.train.manual_mode = manual or false
        end
    elseif entity.type == "construction-robot" or entity.type == "logistic-robot" then
      -- mobile entities without configuration
      entity.destroy({raise_destroy=true})
      surface.create_entity(info)
    --elseif (entity.type == "transport-belt" or entity.type == "underground-belt") and not now then
    elseif data.player_index and delayedPlacement[entity.type] and not now then -- don't delay replacement for robot/platform building
      delayed(data, delayedPlacement[entity.type])
    elseif entity.type == "space-platform-hub" then
      -- fast-replace doesn't work, and inventory needs to be preserved (trash inventory should be empty, but just in case)
      local inv1 = entity.get_inventory(defines.inventory.hub_main).get_contents()
      local inv2 = entity.get_inventory(defines.inventory.hub_trash).get_contents()
      local res = surface.create_entity(info)
      if res and res.valid then
        for _, elem in pairs(inv1) do res.get_inventory(defines.inventory.hub_main).insert(elem) end
        for _, elem in pairs(inv2) do res.get_inventory(defines.inventory.hub_trash).insert(elem) end
      end
    else
      -- fast-replace
      --entity.destroy()
      local res = surface.create_entity(info)
      --if not res then
      --  -- assume underground belt
      --  print("couldn't fast replace")
      --  print(entity)
      --  entity.destroy()
      --  local res = surface.create_entity(info)
      --  if not res then game.print("unable to place new entity") end
      --end
      if res and res.valid and entity.valid then
        -- somehow, original entity wasn't replaced
        -- this means fast replace didn't work -> need fix!
        entity.destroy({raise_destroy=true})
      end
    end
end

local categories = {
  trains = {"locomotive"},
  wagon = {"cargo-wagon", "fluid-wagon", "artillery-wagon"},
  tank = {"storage-tank"},
  silo = {"rocket-silo"},
  roboport = {"roboport"},
  drill = {"mining-drill"},
  agritower = {"agricultural-tower"},
  heat = {"heat-pipe", "reactor", "boiler"},
  cargopad = {"cargo-landing-pad"},
  hub = {"space-platform-hub"},
  turret = {"ammo-turret", "fluid-turret", "electric-turret"},
  robot = {"construction-robot", "logistic-robot"}, -- also items!
  underground = {"underground-belt", "pipe-to-ground"},
  belt = {"transport-belt", "splitter", "lane-splitter", "loader", "loader-1x1"},
  all = {"locomotive","cargo-wagon","fluid-wagon","artillery-wagon","storage-tank","rocket-silo","roboport",
  "mining-drill","agricultural-tower","heat-pipe", "reactor", "boiler","cargo-landing-pad","space-platform-hub",
  "ammo-turret", "fluid-turret", "electric-turret","construction-robot", "logistic-robot","underground-belt",
  "pipe-to-ground","transport-belt", "splitter", "lane-splitter", "loader", "loader-1x1"},
  ["2.1-minimal"] = {"storage-tank"},
  ["2.1-full"] = {"locomotive","cargo-wagon","fluid-wagon","artillery-wagon","storage-tank","rocket-silo"}
}

local function store(e, props)
  local s = {}
  for _,j in pairs(props) do
    s[j] = e[j]
  end
  return s
end

local function restore(e, data)
  for i,j in pairs(data or {}) do
    e[i] = j
  end
end

local function undoCategory(cat, redo)
  local todo = {}
  if not categories[cat] then
    game.print("available categories:")
    for i,j in pairs(categories) do game.print(i) end
    return false
  end
  for _,j in pairs(categories[cat]) do
    todo[j] = true
  end
  local loc = todo["locomotive"]
  local wag = todo["cargo-wagon"] or todo["fluid-wagon"] or todo["artillery-wagon"]
  if loc or wag then
    -- stop all trains with quality rolling stock in them
    -- replace relevant rolling stock
    -- re-start trains (same schedule, same speed, grid/cargo/etc.)
    -- TODO
  end
  -- easy to replace
  local specials = {
    -- rolling stock needs special handling; no fast replace
    ["locomotive"] = "block",
    ["cargo-wagon"] = "block",
    ["fluid-wagon"] = "block",
    ["artillery-wagon"] = "block",
    ["storage-tank"] = {},
    ["rocket-silo"] = {"rocket_parts", "energy"},
    ["roboport"] = {"energy"},
    ["mining-drill"] = {"energy"},
    ["agricultural-tower"] = {},
    ["heat-pipe"] = {},
    ["reactor"] = {},
    ["boiler"] = {},
    ["cargo-landing-pad"] = function(entity, restore)
      if not restore then
        return entity.get_inventory(defines.inventory.cargo_landing_pad_trash).get_contents()
      end
      for i,j in pairs(restore) do
        local r = entity.get_inventory(defines.inventory.cargo_landing_pad_trash).insert(j)
        if r<j.count then
          entity.get_main_inventory().insert({name=j.name,quality=j.quality,count=j.count-r})
        end
      end
    end, -- everything else seems to be covered by fast replace
    ["space-platform-hub"] = "block", -- no fast replace - deletes stored items etc., might mess with other mods?
    ["ammo-turret"] = {"damage_dealt","kills"},
    ["fluid-turret"] = {"damage_dealt","kills"},
    ["electric-turret"] = {"damage_dealt","kills", "energy"},
    ["construction-robot"] = "block", -- carried items, orders; no fast replace
    ["logistic-robot"] = "block",
    ["underground-belt"] = {},
    ["pipe-to-ground"] = {},
    ["transport-belt"] = {},
    ["splitter"] = {},
    ["lane-splitter"] = {},
    ["loader"] = {},
    ["loader-1x1"] = {}
  }
  for i,_ in pairs(todo) do
    if specials[i] == "block" then
      game.print("skipping "..i.. " (not yet implemented)")
    elseif not specials[i] then
      game.print("error 1")
      game.print(i)
    else
      -- find all
      local spec = specials[i]
      local count = 0
      for _,s in pairs(game.surfaces) do for _, e in pairs(s.find_entities_filtered({type=i,quality={quality="normal",comparator=">"}})) do repeat
      -- replace with respect to declared specials
        if redo and mqsForward[e.name] or mqsReverse[e.name] then
          -- type specific stuff
          local filters = nil
          local ltype = nil
          if e.type == "loader" or e.type == "loader-1x1" then
            ltype = e.loader_type
            filters = {}
            for n=1,e.filter_slot_count do
              filters[n] = e.get_filter(n)
            end
          end
          ltype = ltype or (e.type == "underground-belt") and e.belt_to_ground_type
          local nname = redo and e.quality.name.."-"..e.name or mqsReverse[e.name]
          if not nname or not (mqsReverse[nname] or mqsForward[nname]) then
            log("no replacement found for "..e.name)
            break
          end
          local info = {name=nname, position=e.position, quality=e.quality, force=e.force, fast_replace=true, orientation=e.orientation, color=e.color, direction=e.direction, mirror=e.mirroring, raise_built=false, spill=false, type=ltype, filters=filters}
          local sto = type(spec) == "function" and spec(e) or store(e, spec)
          local res = s.create_entity(info)
          if res then
            count = count + 1
            local _ = type(spec) == "function" and spec(e, sto) or restore(e, data)
            if e.valid then e.destroy() end
          end
        end
      until true end end
      if count>0 then game.print(i..": "..count.." entities replaced") end
    end
  end
end

local function on_command(event)
  if event.name == "mqs-reset" then
    undoCategory(event.parameter)
  elseif event.name == "mqs-apply" then
    undoCategory(event.parameter, true)
  end
end

commands.add_command("mqs-reset", "Replaces custom quality entities with their vanilla versions. Usage: /mqs-reset <category>",on_command)
commands.add_command("mqs-apply", "Applies the quality scaling replacement on entities that were placed before MQS was installed. Usage: /mqs-apply <category>",on_command)

--script.on_event(defines.events.on_console_command, on_command)

-- todo: implement logic to optionally replace all existing quality buildings that are not affected yet

script.on_event(defines.events.on_built_entity, on_built)
script.on_event(defines.events.on_robot_built_entity, on_built)
script.on_event(defines.events.on_space_platform_built_entity, on_built)
script.on_event(defines.events.script_raised_built, on_built)

script.on_event(defines.events.on_space_platform_changed_state, function(event)
  if event.old_state == defines.space_platform_state.starter_pack_on_the_way then
    -- assume that the platform exists now
    local entity = event.platform.hub
    on_built({entity = entity, player_index = nil})
  end
end)

script.on_init(function()
    storage.name_lookup = {}
    name_lookup = storage.name_lookup
    qualities = {}
    for qn, q in pairs(prototypes.quality) do
      qualities[qn] = q
      if not qname and qn ~= "normal" then
        qname = qn
      end
    end
    if script.active_mods["ElectricTrains"] then
      for _, name in pairs(mqsForward["deg-electric-locomotive"]) do
        remote.call("electrictrains","register",name, "deg-electric-locomotive-fuel-dummy")
      end
    end
end)
script.on_load(function()
    name_lookup = storage.name_lookup
    qualities = {}
    for qn, q in pairs(prototypes.quality) do
      qualities[qn] = q
      if not qname and qn ~= "normal" then
        qname = qn
      end
    end
end)

script.on_configuration_changed(function()
    storage.name_lookup = {}
    name_lookup = storage.name_lookup
    if script.active_mods["ElectricTrains"] then
      for _, name in pairs(mqsForward["deg-electric-locomotive"]) do
        remote.call("electrictrains","register",name, "deg-electric-locomotive-fuel-dummy")
      end
    end
end)




-- TODO
-- - add command that allows category-based replacement of entities with their correct qualitized version or their base version (for install/uninstall situations)
--   - in the case of trains, simply flag 
-- - add function that replaces flagged trains on arrival in station, and notifies the player when all flagged trains have been replaced
-- - either a) add hotkey to switch between underground item and qualitized blueprint, or b) replace undergrounds in hand with qualitized item, then replace items in inventory with normal ones when clearing hand
--   - practically, an override for "q" on a placed underground entity to switch between the blueprint and the item might be sufficient. alt+scroll quality changes would still complicate things though...

