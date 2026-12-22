-- Vendor purchases, sales and repairs. Loaded after BigLedger.lua; uses ns.AddEntry, ns.RemoveEntry, ns.ItemInfo,
-- ns.ItemIDFromLink and ns.Debug.
--
-- Purchases: hooking BuyMerchantItem (or PickupMerchantItem, for dragging an item off the vendor) starts
-- watching that item's count in the bags. The purchase is recorded when the count rises, at the vendor's
-- listed price, so a purchase that failed (full bags, no money) records nothing.
--
-- Sales: every sold item goes to the end of the vendor's buyback list, with its count and price. New rows
-- there are the sales, however the item was sold. Buying one back undoes its sale, once the item is in the bags.
-- The list holds 12 rows. Full of equal stacks, it looks the same after selling another, so then the money
-- received tells how many were sold (CheckFullList).
-- A row is only recorded once its items have left the bags since the vendor opened (SaleLeftBags). The list
-- outlives the visit, and rows from an earlier vendor were once taken for new sales again and again.
--
-- Repairs: hooking RepairAllItems, or a click on an item with the repair cursor, remembers what repairing
-- everything costs. What that cost then falls by is what was paid. Repairs the guild bank pays aren't recorded.

local ADDON, ns = ...

local CLOSE_GRACE = 2    -- seconds after the vendor closes for the last bag update to arrive
local SELL_WINDOW = 10   -- seconds after a sell action that new buyback rows count as sales
local RETURN_WINDOW = 10 -- seconds after a buyback for the item to arrive
local BUYBACK_ROWS = BUYBACK_ITEMS_PER_PAGE or 12  -- the most the buyback list holds
local REPAIR_WINDOW = 10 -- seconds after a repair action for the repair cost to fall

local isOpen = false
local closed = false     -- the vendor has closed, and isOpen only lasts for the CLOSE_GRACE
local visit = 0          -- counts vendor visits, so an old visit's close timer can't end a new one
local vendorName
local watched = {}       -- [itemID] = { link, unitPrice, have }: items being bought, and their last count
local visitEntries = {}  -- [kind:itemID:unitPrice] = entry: repeat buys and sales in one visit share an entry
local buyback = {}       -- the buyback list as last seen: { price, count, link, itemID }, oldest first
local previous           -- the buyback list before its last change, and how many of its new rows are recorded
local recordedRows = 0
local returning = {}     -- [itemID] = { have, items }: items being bought back, and their last count in the bags
local boughtBack = 0     -- buybacks whose rows haven't left the list yet
local lastSell = -math.huge
local lastMoney          -- the money at the last check
local unclaimed = 0      -- money received that no recorded sale explains; below 0 while a sale's money is on its way
local repair             -- { cost, money, time }: repairing, with the full repair cost and the money before it
local toSell = 0         -- stacks sold by recent sell actions and not recorded yet, the most that can be new sales
local bagStart = {}      -- [itemID] = count in the bags when the vendor opened
local cameIn = {}        -- [itemID] = bought or bought back since
local soldHere = {}      -- [itemID] = recorded as sold since
local waiting = {}       -- { item, time }: new rows whose items hadn't left the bags yet

-------------------------------------------------------------------------------
-- Reading the vendor
-------------------------------------------------------------------------------

local function ItemCount(itemID)
    local getCount = (C_Item and C_Item.GetItemCount) or GetItemCount
    return getCount and getCount(itemID) or 0
end

-- What the bags hold, by item ID.
local function CountBags()
    local counts = {}
    if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return counts end
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4) do
        local ok, n = pcall(C_Container.GetContainerNumSlots, bag)
        for slot = 1, ok and n or 0 do
            local ok2, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
            if ok2 and info and info.itemID then counts[info.itemID] = true end
        end
    end
    for itemID in pairs(counts) do counts[itemID] = ItemCount(itemID) end
    return counts
end

-- Whether a row's items have left the bags since the vendor opened, beyond the sales recorded already.
local function SaleLeftBags(item)
    local id = item.itemID
    local gone = (bagStart[id] or 0) + (cameIn[id] or 0) - ItemCount(id) - (soldHere[id] or 0)
    return gone >= item.count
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
            cameIn[itemID] = (cameIn[itemID] or 0) + item.count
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
        if gained > 0 then
            cameIn[itemID] = (cameIn[itemID] or 0) + gained
            Record("purchase", itemID, w.link, gained, floor(gained * w.unitPrice + 0.5))
        end
    end
end

local function SameRow(a, b)
    return a.price == b.price and a.count == b.count and (not a.itemID or not b.itemID or a.itemID == b.itemID)
end

local function RecordSale(item)
    soldHere[item.itemID] = (soldHere[item.itemID] or 0) + item.count
    Record("sale", item.itemID, item.link, item.count, item.price)
    unclaimed = unclaimed - item.price
end

-- Rows whose items are still in the bags wait for them to leave: the list can change before the bags do.
local function RecordSales(list, first, last)
    for i = first, last do
        local item = list[i]
        if SaleLeftBags(item) then
            RecordSale(item)
        else
            waiting[#waiting + 1] = { item = item, time = GetTime() }
        end
    end
    toSell = toSell - (last - first + 1)
end

-- Records the waiting rows whose items have left the bags. Those that never do weren't sold now.
local function CheckWaiting()
    for i = #waiting, 1, -1 do
        local w = waiting[i]
        if SaleLeftBags(w.item) then
            table.remove(waiting, i)
            RecordSale(w.item)
        elseif GetTime() - w.time > SELL_WINDOW or (closed and GetTime() - w.time > CLOSE_GRACE) then
            table.remove(waiting, i)
            ns.Debug("vendor: buyback row not recorded, the item never left the bags", w.item.link, "x" .. w.item.count)
        end
    end
end

-- Sales a full list doesn't show. old is the list before, and recorded how many of the new list's last rows are
-- recorded already. If n more sales would have turned old into the same list, and those rows are worth exactly the
-- money no sale explains, they were sold. Returns how many.
local function CheckFullList(old, list, recorded)
    if #list < BUYBACK_ROWS or #old ~= #list or GetTime() - lastSell > SELL_WINDOW then return 0 end
    local last, worth = #list - recorded, 0
    for n = 1, min(last, toSell) do
        worth = worth + list[last - n + 1].price
        if worth > unclaimed then return 0 end
        if worth == unclaimed then
            for i = 1, last - n do
                if not SameRow(list[i], old[i + recorded + n]) then return 0 end
            end
            ns.Debug("vendor: full buyback list,", n, "more sold by the money", unclaimed)
            RecordSales(list, last - n + 1, last)
            return n
        end
    end
    return 0
end

local function CheckMoney()
    local money = GetMoney()
    unclaimed = unclaimed + max(0, money - (lastMoney or money))
    lastMoney = money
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
            if SameRow(buyback[j], new) then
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
        RecordSales(list, first, #list)
    elseif known < #list then
        ns.Debug("vendor:", #list - known, "buyback rows without a sell action, ignored")
    end
    -- The money can come after the list, so the list before the last change is kept for the next check.
    if known < #list then previous, recordedRows = buyback, #list - known end
    buyback = list
    if previous then recordedRows = recordedRows + CheckFullList(previous, list, recordedRows) end
    CheckFullList(list, list, 0)
end

-- One entry per visit, however many items were repaired one by one.
local function RecordRepair(price)
    local entry = visitEntries.repair
    if entry then
        entry.price = entry.price + price
        ns.Debug("vendor repair +", price, "now", entry.price)
        if ns.RefreshWindow then ns.RefreshWindow() end
        return
    end
    visitEntries.repair = ns.AddEntry({
        kind = "repair", source = "vendor", vendor = vendorName, item = "Repairs", count = 1, price = price,
        noItem = true,
    })
end

local function RepairCost()
    return GetRepairAllCost and GetRepairAllCost() or 0
end

local function CheckRepair()
    if not repair then return end
    if GetTime() - repair.time > REPAIR_WINDOW then
        repair = nil
        return
    end
    local paid
    if closed then
        -- The repair cost can't be read without a vendor, so go by the money.
        paid = min(repair.cost, repair.money - GetMoney())
    else
        paid = repair.cost - RepairCost()
    end
    if paid <= 0 then return end
    repair.cost, repair.money = repair.cost - paid, GetMoney()
    if repair.cost <= 0 then repair = nil end
    RecordRepair(paid)
end

local function OnUpdate()
    if not (isOpen and ns.char) then return end
    CheckMoney()
    CheckRepair()
    CheckReturns()
    CheckPurchases()
    CheckWaiting()
    CheckSales()
    CheckWaiting()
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
    if GetTime() - lastSell > SELL_WINDOW then toSell, unclaimed = 0, 0 end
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

local function StartRepair()
    if repair then CheckRepair() end
    if repair then
        repair.time = GetTime()
        return
    end
    local cost = RepairCost()
    ns.Debug("vendor repairing, full cost", cost, "money", GetMoney())
    if cost > 0 then repair = { cost = cost, money = GetMoney(), time = GetTime() } end
end

local function OnRepairAll(guildBank)
    if guildBank then
        if repair then CheckRepair() end
        repair = nil
        ns.Debug("vendor repair paid by the guild bank, not recorded")
    else
        StartRepair()
    end
end

-- A click on an item, equipped or in a bag, repairs it while the repair cursor is on.
local function OnPickupItem()
    if isOpen and InRepairMode and InRepairMode() then StartRepair() end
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
Hook(_G, "RepairAllItems", OnRepairAll)
Hook(_G, "PickupInventoryItem", OnPickupItem)
Hook(_G, "PickupContainerItem", OnPickupItem)
Hook(C_Container, "PickupContainerItem", OnPickupItem)

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local function StartVisit()
    visit = visit + 1
    isOpen, closed = true, false
    wipe(watched)
    wipe(visitEntries)
    wipe(returning)
    lastSell, toSell, boughtBack = -math.huge, 0, 0
    lastMoney, unclaimed, previous = GetMoney(), 0, nil
    bagStart = CountBags()
    wipe(cameIn)
    wipe(soldHere)
    wipe(waiting)
    buyback = ReadBuyback()  -- sold on earlier visits
    local name = UnitName("npc")
    vendorName = not (issecretvalue and issecretvalue(name)) and name or nil
    ns.Debug("vendor opened", vendorName, "buyback rows", #buyback)
    LearnPrices()
end

local function EndVisit()
    local ending = visit
    closed = true
    C_Timer.After(CLOSE_GRACE, function()
        if visit ~= ending then return end
        OnUpdate()
        isOpen, repair = false, nil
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
for _, event in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "MERCHANT_UPDATE", "BAG_UPDATE_DELAYED", "PLAYER_MONEY",
    "UPDATE_INVENTORY_DURABILITY" }) do
    pcall(frame.RegisterEvent, frame, event)
end
