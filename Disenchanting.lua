-- Disenchants: records each destroyed item with the materials it gave, and works out what both are worth.
-- Loaded after Crafting.lua; provides ns.Disenchants(since, till, allChars) and ns.MaterialsText(materials).
--
-- Saved as entries of kind "disenchant" with materials = { { itemID, count }, ... }. How the client reports one
-- (confirmed in game): the Disenchant cast starts, it succeeds, and a loot window opens whose source is the
-- destroyed item's GUID. The item still exists at the start of the cast, so that's when GUIDs are read.

local _, ns = ...

local DISENCHANT = 13262    -- spell ID
local LOOT_WINDOW = 10      -- seconds after the cast in which the loot can arrive
local AUCTION_CUT = 0.05
local WEAPON, ARMOR = 2, 4  -- item classes that can be disenchanted

-------------------------------------------------------------------------------
-- Recording
-------------------------------------------------------------------------------

local candidates = {}  -- [item GUID] = { itemID, link } for the weapons and armor in the bags at the cast
local finished         -- GetTime() of the last finished disenchant

local function Secret(value)
    return issecretvalue and issecretvalue(value)
end

local function ReadCandidates()
    wipe(candidates)
    finished = nil
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4) do
        for slot = 1, C_Container.GetContainerNumSlots(bag) do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and info.hyperlink then
                local _, _, _, _, _, class = C_Item.GetItemInfoInstant(info.itemID)
                if class == WEAPON or class == ARMOR then
                    local guid = C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(bag, slot))
                    if guid then candidates[guid] = { itemID = info.itemID, link = info.hyperlink } end
                end
            end
        end
    end
end

-- LOOT_READY fires more than once per window; a recorded item is no candidate anymore.
local function ReadLoot()
    if not finished or GetTime() - finished > LOOT_WINDOW then return end
    local found = {}  -- [item GUID] = materials
    for slot = 1, GetNumLootItems() do
        local itemID = ns.ItemIDFromLink(GetLootSlotLink(slot))
        local sources = { GetLootSourceInfo(slot) }  -- guid, count, guid, count, ...
        for i = 1, #sources, 2 do
            local guid, count = sources[i], sources[i + 1]
            if itemID and not Secret(guid) and candidates[guid] then
                found[guid] = found[guid] or {}
                table.insert(found[guid], { itemID = itemID, count = count or 1 })
            end
        end
    end
    for guid, materials in pairs(found) do
        local item = candidates[guid]
        candidates[guid] = nil
        ns.AddEntry({
            kind = "disenchant", source = "disenchant", item = item.link:match("%[(.-)%]"),
            link = item.link, itemID = item.itemID, count = 1, materials = materials,
        })
        ns.Debug("disenchanted", item.link, "into", ns.MaterialsText(materials))
    end
end

local handlers = {
    UNIT_SPELLCAST_SENT = function(_, _, _, spellID)
        if not Secret(spellID) and spellID == DISENCHANT then ReadCandidates() end
    end,
    UNIT_SPELLCAST_SUCCEEDED = function(_, _, spellID)
        if not Secret(spellID) and spellID == DISENCHANT then finished = GetTime() end
    end,
    LOOT_READY = ReadLoot,
}

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
    if not ns.char then return end
    local ok, err = pcall(handlers[event], ...)
    if not ok then ns.Debug("error in", event, err) end
end)
for event in pairs(handlers) do
    if event:find("^UNIT_") then
        pcall(frame.RegisterUnitEvent, frame, event, "player")
    else
        pcall(frame.RegisterEvent, frame, event)
    end
end

-------------------------------------------------------------------------------
-- Values
-------------------------------------------------------------------------------

-- "[Strange Dust] x2, [Lesser Magic Essence]"
function ns.MaterialsText(materials)
    local parts = {}
    for i, m in ipairs(materials or {}) do
        local name, link = ns.ItemInfo(m.itemID)
        parts[i] = (link or name or ("item " .. m.itemID)) .. (m.count > 1 and (" x" .. m.count) or "")
    end
    return table.concat(parts, ", ")
end

-- From the whole history of the characters on this auction house: what an item cost on average by name, since
-- variants with a suffix share an ID, and what one brought at the auction house after the cut by ID.
local function Averages()
    local bought, sold = {}, {}
    local function Add(list, key, copper, count)
        if not key then return end
        local a = list[key] or { copper = 0, count = 0 }
        a.copper, a.count = a.copper + copper, a.count + count
        list[key] = a
    end
    for _, char in pairs(ns.EconomyCharacters()) do
        for _, e in ipairs(char.entries or {}) do
            local count = e.count or 1
            if e.price and count > 0 then
                local kind = ns.MoneyKind(e)
                if kind == "purchase" then
                    Add(bought, ns.EntryName(e), e.price, count)
                elseif kind == "sale" and e.source ~= "vendor" then
                    Add(sold, e.itemID or ns.ItemIDForName(ns.EntryName(e)), e.price - (e.cut or 0), count)
                end
            end
        end
    end
    return bought, sold
end

-- What a vendor pays for one, or nil if vendors don't buy it or the client hasn't loaded the item.
local function VendorValue(item)
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local sellPrice = item and select(11, getInfo(item))
    return sellPrice and sellPrice > 0 and sellPrice or nil
end

-- The disenchanted items from since up to till (nil: now) that pass the window's filters, one per name:
-- { name, item (for sorting), itemID, link, count, recent, paid (each), costSource, cost, worth, profit, unpriced, materials }.
-- paid: the average purchase price, else the crafting cost if BigLedger saw it being crafted, else what a vendor
-- would have paid for it (costSource "vendor value"), else nil, and then cost is 0. materials = { { itemID, count, unit, source, market }, ... }, the most valuable first; unit is what
-- one is worth: the average sale after the cut, else the price source's (market), else what one costs to buy.
-- unpriced counts the materials without any of those; with one, there's no profit.
function ns.Disenchants(since, till, allChars)
    local bought, sold = Averages()
    local prices = ns.PurchasePrices(0)
    local crafted = ns.CraftTotals(0, nil, true)
    local function Price(m)
        local s, market = sold[m.itemID], ns.MarketPrice(m.itemID)
        if s then
            m.unit, m.source = s.copper / s.count, "your sales"
        elseif market then
            m.unit, m.source, m.market = market * (1 - AUCTION_CUT), ns.PriceSourceName(), true
        elseif prices[m.itemID] then
            m.unit, m.source = prices[m.itemID].unit, prices[m.itemID].vendor and "vendor" or "bought"
        end
    end

    local items, byName = {}, {}
    for _, e in ipairs(ns.ui.SourceEntries(allChars)) do
        if e.kind == "disenchant" and ns.InRange(e.time, since, till) and ns.ui.MatchesFilter(e) then
            local name = ns.EntryName(e) or "?"
            local n = byName[name]
            if not n then
                n = { name = name, item = name:lower(), itemID = e.itemID, link = e.link, count = 0, recent = 0,
                    materials = {}, byID = {} }
                byName[name] = n
                items[#items + 1] = n
            end
            n.count = n.count + 1
            n.recent = max(n.recent, e.time or 0)
            for _, m in ipairs(e.materials or {}) do
                local total = n.byID[m.itemID]
                if not total then
                    total = { itemID = m.itemID, count = 0 }
                    n.byID[m.itemID] = total
                    n.materials[#n.materials + 1] = total
                end
                total.count = total.count + m.count
            end
        end
    end

    for _, n in ipairs(items) do
        local b = bought[n.name]
        if b then
            n.paid, n.costSource = b.copper / b.count, "bought"
        elseif crafted[n.itemID] then
            local craft = ns.CraftCost(n.itemID, 0, nil, prices, nil, true)
            if craft and craft.unknown == 0 then n.paid, n.costSource = craft.unit, "crafted" end
        end
        if not n.paid then
            n.paid = VendorValue(n.link or n.itemID)
            n.costSource = n.paid and "vendor value"
        end
        n.cost, n.worth, n.unpriced = (n.paid or 0) * n.count, 0, 0
        for _, m in ipairs(n.materials) do
            Price(m)
            if m.unit then n.worth = n.worth + m.unit * m.count else n.unpriced = n.unpriced + 1 end
            n.market = n.market or m.market
        end
        table.sort(n.materials, function(a, b2)
            local va, vb = (a.unit or 0) * a.count, (b2.unit or 0) * b2.count
            if va ~= vb then return va > vb end
            return a.itemID < b2.itemID
        end)
        if n.unpriced == 0 then n.profit = n.worth - n.cost end
    end
    return items
end
