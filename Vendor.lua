-- Vendor purchases and sales. Loaded after Ledger.lua; uses ns.AddEntry, ns.RemoveEntry, ns.ItemInfo,
-- ns.ItemIDFromLink and ns.Debug.
--
-- Purchases: hooking BuyMerchantItem (or PickupMerchantItem, for dragging an item off the vendor) starts
-- watching that item's count in the bags. The purchase is recorded when the count rises, at the vendor's
-- listed price, so a purchase that failed (full bags, no money) records nothing.
--
-- Sales: every sold item goes to the end of the vendor's buyback list, with its count and price. New rows
-- there are the sales, however the item was sold. Buying one back undoes its sale.

local ADDON, ns = ...

local CLOSE_GRACE = 2    -- seconds after the vendor closes for the last bag update to arrive
local SELL_WINDOW = 10   -- seconds after a sell action that new buyback rows count as sales

local isOpen = false
local visit = 0          -- counts vendor visits, so an old visit's close timer can't end a new one
local vendorName
local watched = {}       -- [itemID] = { link, unitPrice, have }: items being bought, and their last count
local visitEntries = {}  -- [kind:itemID:unitPrice] = entry: repeat buys and sales in one visit share an entry
local buyback = {}       -- the buyback list as last seen: { price, count, link, itemID }, oldest first
local pendingBuyback     -- index the player is buying back
local lastSell = -math.huge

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

-- Remembers what the vendor charges per unit (LedgerDB.vendorPrices, account-wide), for the crafting
-- cost of ingredients the player hasn't bought. Limited stock is left out: it can't be relied on.
local function LearnPrices()
    if not LedgerDB then return end
    LedgerDB.vendorPrices = LedgerDB.vendorPrices or {}
    local prices, changed = LedgerDB.vendorPrices, 0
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

local function ReadBuyback()
    local list = {}
    local n = GetNumBuybackItems and GetNumBuybackItems() or 0
    for i = 1, n do
        local _, _, price, count = GetBuybackItemInfo(i)
        local link = GetBuybackItemLink and GetBuybackItemLink(i)
        list[i] = { price = price or 0, count = count or 1, link = link, itemID = ns.ItemIDFromLink(link) }
    end
    return list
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

local function CheckPurchases()
    for itemID, w in pairs(watched) do
        local have = ItemCount(itemID)
        local gained = have - w.have
        w.have = have
        if gained > 0 then Record("purchase", itemID, w.link, gained, floor(gained * w.unitPrice + 0.5)) end
    end
end

local function CheckSales()
    local list = ReadBuyback()
    -- A closed vendor may report an empty list.
    if #list == 0 and not pendingBuyback then return end
    if pendingBuyback and #list < #buyback then
        local item = table.remove(buyback, pendingBuyback)
        pendingBuyback = nil
        if item then UndoSale(item) end
    end

    -- The list keeps its newest rows, so what was seen before is the longest end of the old list
    -- that the new one starts with. Everything after it is new.
    local known = 0
    for length = min(#buyback, #list), 1, -1 do
        local same = true
        for i = 1, length do
            local old, new = buyback[#buyback - length + i], list[i]
            if old.price ~= new.price or old.count ~= new.count then same = false break end
        end
        if same then known = length break end
    end
    if known < #list and GetTime() - lastSell <= SELL_WINDOW then
        for i = known + 1, #list do
            if not list[i].itemID then return end  -- not loaded yet: look again at the next update
        end
        for i = known + 1, #list do
            local item = list[i]
            if item.price > 0 then Record("sale", item.itemID, item.link, item.count, item.price) end
        end
    elseif known < #list then
        ns.Debug("vendor:", #list - known, "buyback rows without a sell action, ignored")
    end
    buyback = list
end

local function OnUpdate()
    if not (isOpen and ns.char) then return end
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
    if isOpen then lastSell = GetTime() end
end

local function OnPickupMerchantItem(index)
    -- Index 0 is dropping the held item on the vendor, which sells it.
    if index == 0 then OnSellAction() else WatchItem(index) end
end

local function OnBuyback(index)
    if not isOpen then return end
    pendingBuyback = index
    -- The item coming back isn't a purchase.
    local item = buyback[index]
    local w = item and item.itemID and watched[item.itemID]
    if w then w.have = w.have + item.count end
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
Hook(C_MerchantFrame, "SellAllJunkItems", OnSellAction)

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local function StartVisit()
    visit = visit + 1
    isOpen = true
    wipe(watched)
    wipe(visitEntries)
    pendingBuyback = nil
    lastSell = -math.huge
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
