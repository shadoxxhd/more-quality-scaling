-- default blacklist
local bl = data.raw["mod-data"] and data.raw["mod-data"]["clone-blacklist"] and data.raw["mod-data"]["clone-blacklist"].data
if not bl then
    data:extend({{type="mod-data", name="clone-blacklist", data={}}})
    bl = data.raw["mod-data"]["clone-blacklist"].data
end

-- agricultural roboport
bl["agricultural-roboport"] = true

-- cargo-ships
for _,name in pairs({"cargo_ship", "boat", "boat_engine", "oil_tanker", "cargo_ship_engine", "oil_rig"}) do
    bl[name] = true
end

-- roboport-wagon-network
bl["roboport-wagon"] = true