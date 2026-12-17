-- Vendor purchases and sales. Loaded after BigLedger.lua; uses ns.AddEntry, ns.RemoveEntry, ns.ItemInfo,
-- ns.ItemIDFromLink and ns.Debug.
--
-- Purchases: hooking BuyMerchantItem (or PickupMerchantItem, for dragging an item off the vendor) starts
-- watching that item's count in the bags. The purchase is recorded when the count rises, at the vendor's
-- listed price, so a purchase that failed (full bags, no money) records nothing.
--
-- Sales: every sold item goes to the end of the vendor's buyback list, with its count and price. New rows
-- there are the sales, however the item was sold. Buying one back undoes its sale, once the item is in the bags.

local ADDON, ns = ...

local CLOSE_GRACE = 2    -- seconds after the vendor closes for the last bag update to arrive
local SELL_WINDOW = 10   -- seconds after a sell action that new buyback rows count as sales
local RETURN_WINDOW = 10 -- seconds after a buyback for the item to arrive

local isOpen = false
local visit = 0          -- counts vendor visits, so an old visit's close timer can't end a new one
local vendorName
local watched = {}       -- [itemID] = { link, unitPrice, have }: items being bought, and their last count
local visitEntries = {}  -- [kind:itemID:unitPrice] = entry: repeat buys and sales in one visit share an entry
local buyback = {}       -- the buyback list as last seen: { price, count, link, itemID }, oldest first
local returning = {}     -- [itemID] = { have, items }: items being bought back, and their last count in the bags
local boughtBack = 0     -- buybacks whose rows haven't left the list yet
local lastSell = -math.huge
local toSell = 0         -- stacks sold by recent sell actions and not recorded yet, the most that can be new sales

-------------------------------------------------------------------------------
-- Reading the vendor
-------------------------------------------------------------------------------

local function ItemCount(itemID)
    local getCount = (C_Item and C_Item.GetItemCount) or GetItemCount
    return getCount and getCount(itemID) or 0
end

-- Price and units per purchase, whether it also costs something other than money, and the stock (-1: unlimited).
local function MerchantItem(index)
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(index)
        if info then return info.price, info.stackCount, info.hasExtendedCost, info.numAvailable end
    elseif GetMerchantItemInfo then
        local _, _, price, stackCount, numAvailable, _, _, extendedCost = GetMerchantItemInfo(index)
        return price, stackCount, extendedCost, numAvailable
    end
end

local function MerchantItemID(index)
    return (GetMerchantItemID and GetMerchantItemID(index))
        or ns.ItemIDFromLink(GetMerchantItemLink and GetMerchantItemLink(index))
end

-- Remembers what the vendor charges per unit (BigLedgerDB.vendorPrices, account-wide), for the crafting
-- cost of ingredients the player hasn't bought. Limited stock is left out: it can't be relied on.
local function LearnPrices()
    if not BigLedgerDB then return end
    BigLedgerDB.vendorPrices = BigLedgerDB.vendorPrices or {}
    local prices, changed = BigLedgerDB.vendorPrices, 0
    for index = 1, GetMerchantNumItems and GetMerchantNumItems() or 0 do
        local price, stackCount, extendedCost, stock = MerchantItem(index)
        local itemID = MerchantItemID(index)
        if itemID and price and price > 0 and not extendedCost and stock == -1 then
            local unit = price / max(1, stackCount or 1)
            if prices[itemID] ~= unit then
                prices[itemID] = unit
                changed = changed + 1
            end
        end
    end
    if changed > 0 then
        ns.Debug("vendor prices: learned", changed)
        if ns.RefreshWindow then ns.RefreshWindow() end
    end
end

-- The buyback list, and whether every row is loaded.
local function ReadBuyback()
    local list, complete = {}, true
    local n = GetNumBuybackItems and GetNumBuybackItems() or 0
    for i = 1, n do
        local _, _, price, count = GetBuybackItemInfo(i)
        local link = GetBuybackItemLink and GetBuybackItemLink(i)
        local itemID = ns.ItemIDFromLink(link)
            or (C_MerchantFrame and C_MerchantFrame.GetBuybackItemID and C_MerchantFrame.GetBuybackItemID(i))
        list[i] = { price = price or 0, count = count or 1, link = link, itemID = itemID }
        complete = complete and itemID ~= nil and list[i].price > 0
    end
    return list, complete
end

-------------------------------------------------------------------------------
-- Recording
-------------------------------------------------------------------------------

local function IsJunk(itemID)
    local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local _, _, quality = getInfo(itemID)
    return quality == 0
end

local function Record(kind, itemID, link, count, price)
    local key = format("%s:%d:%.4f", kind, itemID, price / count)
    local entry = visitEntries[key]
    if entry then
        entry.count = entry.count + count
        entry.price = entry.price + price
        ns.Debug("vendor", kind, link, "+" .. count, "price", price, "now x" .. entry.count, entry.price)
        if ns.RefreshWindow then ns.RefreshWindow() end
        return
    end
    local name, cachedLink = ns.ItemInfo(itemID)
    visitEntries[key] = ns.AddEntry({
        kind = kind, source = "vendor", vendor = vendorName,
        item = name, link = link or cachedLink, itemID = itemID,
        count = count, price = price, junk = kind == "sale" and IsJunk(itemID) or nil,
    })
end

-- Takes a bought-back item off its newest matching sale.
local function UndoSale(item)
    local entries = ns.char.entries
    for i = #entries, 1, -1 do
        local e = entries[i]
        if e.source == "vendor" and e.kind == "sale" and e.itemID == item.itemID and e.count >= item.count then
            e.count = e.count - item.count
            e.price = e.price - item.price
            ns.Debug("vendor buyback", item.link, "x" .. item.count, "price", item.price)
            if e.count <= 0 then
                for key, entry in pairs(visitEntries) do
                    if entry == e then visitEntries[key] = nil end
                end
                ns.RemoveEntry(e)
            elseif ns.RefreshWindow then
                ns.RefreshWindow()
            end
            return
        end
    end
    ns.Debug("vendor buyback of an unrecorded sale", item.link, "x" .. item.count)
end

-------------------------------------------------------------------------------
-- Noticing purchases and sales
-------------------------------------------------------------------------------

-- Runs before CheckPurchases, so an item coming back isn't taken for a purchase.
local function CheckReturns()
    for itemID, r in pairs(returning) do
        local have = ItemCount(itemID)
        local gained = have - r.have
        while r.items[1] and gained >= r.items[1].count do
            local item = table.remove(r.items, 1)
            gained = gained - item.count
            local w = watched[itemID]
            if w then w.have = w.have + item.count end
            UndoSale(item)
        end
        r.have = have - max(0, gained)
        if not r.items[1] or GetTime() - r.time > RETURN_WINDOW then returning[itemID] = nil end
    end
end

local function CheckPurchases()
    for itemID, w in pairs(watched) do
        local have = ItemCount(itemID)
        local gained = have - w.have
        w.have = have
        if gained > 0 then Record("purchase", itemID, w.link, gained, floor(gained * w.unitPrice + 0.5)) end
    end
end

local function CheckSales()
    local list, complete = ReadBuyback()
    -- Only buybacks make the list shorter. With a full list, a sale first gives one without the older rows;
    -- comparing with that made them all look new again. A closed vendor may report an empty list too.
    if not complete or #list < #buyback - boughtBack then
        ns.Debug("vendor: partial buyback list ignored, rows", #list, "seen", #buyback, "loaded", complete)
        return
    end
    boughtBack = max(0, boughtBack - max(0, #buyback - #list))

    -- Rows leave the list when they're bought back, or from the start when it's full, and new ones go to the
    -- end. So the rows seen before are those that still follow the old list's order, and the rest are new.
    local known, at = 0, 0
    for i, new in ipairs(list) do
        local match
        for j = at + 1, #buyback do
            local old = buyback[j]
            if old.price == new.price and old.count == new.count
                and (not old.itemID or not new.itemID or old.itemID == new.itemID) then
                match = j
                break
            end
        end
        if not match then break end
        known, at = i, match
    end
    if known < #list and GetTime() - lastSell <= SELL_WINDOW then
        local first = max(known + 1, #list - toSell + 1)
        if first > known + 1 then ns.Debug("vendor:", #list - known, "new buyback rows, sold only", toSell) end
        for i = first, #list do
            local item = list[i]
            Record("sale", item.itemID, item.link, item.count, item.price)
        end
        toSell = toSell - (#list - first + 1)
    elseif known < #list then
        ns.Debug("vendor:", #list - known, "buyback rows without a sell action, ignored")
    end
    buyback = list
end

local function OnUpdate()
    if not (isOpen and ns.char) then return end
    CheckReturns()
    CheckPurchases()
    CheckSales()
end

-------------------------------------------------------------------------------
-- Hooks: what the player is doing. They run after the call, but before the server's answer.
-------------------------------------------------------------------------------

local function WatchItem(index, quantity)
    if not isOpen or type(index) ~= "number" then return end
    local price, stackCount, extendedCost = MerchantItem(index)
    local link = GetMerchantItemLink and GetMerchantItemLink(index)
    local itemID = MerchantItemID(index)
    ns.Debug("vendor buy", index, link, "quantity", quantity, "price", price, "per", stackCount,
        "other cost", extendedCost, "money", GetMoney())
    -- Items that cost tokens or other items aren't tracked.
    if not itemID or not price or price <= 0 or extendedCost then return end
    local w = watched[itemID]
    if not w then
        w = { have = ItemCount(itemID) }
        watched[itemID] = w
    end
    w.link = link
    w.unitPrice = price / max(1, stackCount or 1)
end

local function OnSellAction()
    if not isOpen then return end
    if GetTime() - lastSell > SELL_WINDOW then toSell = 0 end
    lastSell = GetTime()
    toSell = toSell + 1
end

local function OnSellAllJunk()
    OnSellAction()
    toSell = math.huge
end

local function OnPickupMerchantItem(index)
    -- Index 0 is dropping the held item on the vendor, which sells it.
    if index == 0 then OnSellAction() else WatchItem(index) end
end

local function OnBuyback(index)
    if not isOpen then return end
    boughtBack = boughtBack + 1
    -- The list as it is now, unless the row has already left it.
    local list = ReadBuyback()
    local item = #list < #buyback and buyback[index] or list[index]
    ns.Debug("vendor buying back", index, item and item.link, "rows", #list, "seen", #buyback)
    if not item or not item.itemID then return end
    local r = returning[item.itemID]
    if not r then
        r = { have = ItemCount(item.itemID), items = {} }
        returning[item.itemID] = r
    end
    r.time = GetTime()
    table.insert(r.items, item)
end

local function Hook(owner, name, fn)
    if not (owner and owner[name]) then return end
    hooksecurefunc(owner, name, function(...)
        local ok, err = pcall(fn, ...)
        if not ok then ns.Debug("hook error", name, err) end
    end)
end

Hook(_G, "BuyMerchantItem", WatchItem)
Hook(_G, "PickupMerchantItem", OnPickupMerchantItem)
Hook(_G, "BuybackItem", OnBuyback)
Hook(_G, "SellCursorItem", OnSellAction)
Hook(_G, "UseContainerItem", OnSellAction)
Hook(C_Container, "UseContainerItem", OnSellAction)
Hook(C_MerchantFrame, "SellAllJunkItems", OnSellAllJunk)

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local function StartVisit()
    visit = visit + 1
    isOpen = true
    wipe(watched)
    wipe(visitEntries)
    wipe(returning)
    lastSell, toSell, boughtBack = -math.huge, 0, 0
    buyback = ReadBuyback()  -- sold on earlier visits
    local name = UnitName("npc")
    vendorName = not (issecretvalue and issecretvalue(name)) and name or nil
    ns.Debug("vendor opened", vendorName, "buyback rows", #buyback)
    LearnPrices()
end

local function EndVisit()
    local ending = visit
    C_Timer.After(CLOSE_GRACE, function()
        if visit ~= ending then return end
        OnUpdate()
        isOpen = false
    end)
end

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event)
    local fn = event == "MERCHANT_SHOW" and StartVisit or event == "MERCHANT_CLOSED" and EndVisit or OnUpdate
    local ok, err = pcall(fn)
    if not ok then ns.Debug("error in", event, err) end
    -- Items the client hadn't loaded when the window opened.
    if event == "MERCHANT_UPDATE" and isOpen then pcall(LearnPrices) end
end)
for _, event in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE", "BAG_UPDATE_DELAYED", "PLAYER_MONEY" }) do
    pcall(frame.RegisterEvent, frame, event)
end
