local name_lookup = nil
local qname = nil

local qualities = nil
local qualityLinks = nil

local lock = false

-- 1s delay seems to work well
local delayedPlacement = {
  --["transport-belt"] = 60,
  --["underground-belt"] = 60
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

local function on_tick()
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

local function checkCursorStack(event)
  -- cursor management
  --for _,p in pairs(game.players) do
  local p = game.players[event.player_index]
  if not settings.get_player_settings(p)["mqs-blueprint-adjustment"].value then return end
  local bp = p.cursor_stack
  if bp and bp.valid_for_read then
    if bp.is_blueprint and bp.is_blueprint_setup() then
      --if bp.get_blueprint_entity_count() > 10 then return end -- TODO: should there be a limit?
      local bpe = bp.get_blueprint_entities() or {} -- BPs can contain tiles only
      local changed = false
      for i,e in pairs(bpe) do
        if e.quality and e.quality ~= "normal" then
          local base = check_entity(e.name)
          if base then
            e.name = e.quality.."-"..base
            changed = true
          end
        end
      end
      if changed then
        bp.set_blueprint_entities(bpe)
      end
    end
  end
end

local function changeCursorQuality(pid, direction)
  local p = game.players[pid]
  local bp = p.cursor_stack
  if bp and bp.valid_for_read then
    if bp.is_blueprint and bp.is_blueprint_setup() then
      local bpe = bp.get_blueprint_entities() or {}
      for i,e in pairs(bpe) do
        e.quality = qualityLinks[e.quality or "normal"][direction] -- abort if some entity would be changed to outside the available quality range (alternative: wrap around instead)
        if not e.quality then return end
        local basename = check_entity(e.name)
        if basename then
          e.name = (e.quality == "normal" and "" or e.quality.."-")..basename
        end
      end
      bp.set_blueprint_entities(bpe)
    end
  end
end

on_built = function(data, now)
    local entity = data.entity
    --storage.last = entity -- debug
    if not entity.valid or lock then return end
    local base = check_entity(entity.name)
    if not base then return end

    local name = (entity.quality.level == 0 and "" or entity.quality.name .. "-") .. base
    if name == entity.name then return end

    -- prevent unnecessary processing for subsequently raised events
    lock = true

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
        filters = (entity.type == "loader" or entity.type == "loader-1x1") and entity.filters or nil, -- loader
    }
    if TRAINS[entity.type] then
        --entity.order_upgrade({force=entity.force,target={name=name,quality=entity.quality}}) -- necessary in 2.0
        local ne = entity.apply_upgrade({name=name,quality=entity.quality})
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
      local res = entity.apply_upgrade({name=name,quality=entity.quality})

      --entity.destroy()
      if not res then
        res = surface.create_entity(info)
      end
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
    if lock ~= 2 then
      lock = false
    end
end

-- todo: implement logic to optionally replace all existing quality buildings that are not affected yet

local function setupQualities()
  qualities = {}
  qualityLinks = {}
  for qn, qual in pairs(prototypes.quality) do
    qualities[qn] = qual
    local nqn = qual.next and qual.next.name
    if nqn then
      if not qualityLinks[qn] then qualityLinks[qn]={} end
      if not qualityLinks[nqn] then qualityLinks[nqn]={} end
      qualityLinks[qn][1]=nqn
      qualityLinks[nqn][-1]=qn
    end
    if not qname and qn ~= "normal" then
      qname = qn
    end
  end
end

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
    setupQualities()
end)
script.on_load(function()
    name_lookup = storage.name_lookup
    setupQualities()
    if storage.ticking then
      script.on_nth_tick(10, on_tick)
    end
end)

script.on_configuration_changed(function()
    storage.name_lookup = {}
    name_lookup = storage.name_lookup
    setupQualities()
end)

script.on_event("on_player_cursor_stack_changed",checkCursorStack)

script.on_event("mqs-qual-up",function(event) changeCursorQuality(event.player_index, 1) end)
script.on_event("mqs-qual-down",function(event) changeCursorQuality(event.player_index, -1) end)

-- TODO
-- - add command that allows category-based replacement of entities with their correct qualitized version or their base version (for install/uninstall situations)
--   - in the case of trains, simply flag 
-- - add function that replaces flagged trains on arrival in station, and notifies the player when all flagged trains have been replaced
-- - either a) add hotkey to switch between underground item and qualitized blueprint, or b) replace undergrounds in hand with qualitized item, then replace items in inventory with normal ones when clearing hand
--   - practically, an override for "q" on a placed underground entity to switch between the blueprint and the item might be sufficient. alt+scroll quality changes would still complicate things though...