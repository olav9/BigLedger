-- Trades with other players. Loaded after BigLedger.lua; uses ns.AddEntry, ns.ItemInfo, ns.ItemIDFromLink and
-- ns.Debug, and ns.MarketPrice (Crafting.lua) when a trade is recorded.
--
-- The trade window is read whenever it changes (TRADE_SHOW, the item and money events, TRADE_ACCEPT_UPDATE).
-- The last reading is recorded when the game says "Trade complete." (ERR_TRADE_COMPLETE, a UI_INFO_MESSAGE),
-- so a cancelled trade records nothing.
--
-- Every completed trade is saved whole in char.trades, for the Trades tab (TradesTab.lua):
--   { time, player, gave = { { itemID, name, link, count }, ... }, got = { ... }, gaveMoney, gotMoney,
--     enchantGive, enchantGet, ourEnchant, theirEnchant }
-- enchantGive/enchantGet name the item in the seventh slot ("will not be traded", for enchanting), which never
-- changes hands, so it's not among the items: ours (enchanted by them: an enchant received) and theirs (enchanted
-- by us: an enchant given). ourEnchant/theirEnchant name the enchant put on it, when known: from the slot's
-- enchantment text (GetTradePlayerItemInfo's 5th return, GetTradeTargetItemInfo's 6th, as on retail and
-- classic), or for theirs from the spell the player cast while the trade was open.
--
-- Every traded item is also a "trade" entry in the ledger (out = true for items given), priced in RecordEntries
-- by the gold (netted, since both sides can add money) and the estimated value of the items that came the other
-- way (ns.TradeValuer: the player's own prices first). Priced ones count as sales or purchases (ns.MoneyKind);
-- `gold` is the part of the price paid in gold. Money without items is only in the Trades tab.

local ADDON, ns = ...

local ENCHANT_SLOT = TRADE_ENCHANT_SLOT or 7
local CLOSE_GRACE = 2  -- seconds after the window closes that "Trade complete." still counts

local isOpen = false
local partner
local last       -- the last reading of the window: { gave, got, gaveMoney, gotMoney, enchantGive, enchantGet }
local accepted = false  -- whether either side has accepted the trade as it stands
local session = 0       -- counts trade windows, so an old window's close timer can't clear a new one
local recordTime        -- when the ledger entries being made happened: now, or an older trade's time when repricing

-- How trades are priced into the ledger. Trades saved with an older version (no or a lower `pricing`) are priced
-- again at login (RepriceTrades): their ledger entries are replaced, keeping their time.
local PRICING = 3  -- 3: enchants named after the enchant alone, so the ledger groups them by it

local function Readable(v)
    return v ~= nil and not (issecretvalue and issecretvalue(v))
end

local function Number(v)
    return Readable(v) and tonumber(v) or 0
end

-- The items on one side, the same item in several slots added up: { { itemID, name, link, count }, ... }.
local function ReadSide(getInfo, getLink)
    local items, byKey = {}, {}
    if not getInfo then return items end
    for slot = 1, ENCHANT_SLOT - 1 do
        local ok, name, _, count = pcall(getInfo, slot)
        if ok and Readable(name) and name ~= "" then
            local okLink, link = false, nil
            if getLink then okLink, link = pcall(getLink, slot) end
            link = okLink and Readable(link) and link or nil
            local itemID = ns.ItemIDFromLink(link)
            local key = itemID or name
            local item = byKey[key]
            if item then
                item.count = item.count + max(1, Number(count))
            else
                item = { itemID = itemID, name = name, link = link, count = max(1, Number(count)) }
                byKey[key] = item
                items[#items + 1] = item
            end
        end
    end
    return items
end

local function SlotText(v)
    return type(v) == "string" and Readable(v) and v ~= "" and v or nil
end

-- The item in the enchant slot, and the enchant on it (the return at enchantIndex), or nil.
local function EnchantSlot(getInfo, enchantIndex)
    if not getInfo then return end
    local values = { pcall(getInfo, ENCHANT_SLOT) }
    if not values[1] then return end
    return SlotText(values[2]), SlotText(values[enchantIndex + 1])
end

local castEnchant  -- the spell the player cast while the trade window was open, for the enchant given

local function Read()
    local ours, ourEnchant = EnchantSlot(GetTradePlayerItemInfo, 5)
    local theirs, theirEnchant = EnchantSlot(GetTradeTargetItemInfo, 6)
    return {
        ourEnchant = ours and ourEnchant or nil,
        theirEnchant = theirs and (theirEnchant or castEnchant) or nil,
        gave = ReadSide(GetTradePlayerItemInfo, GetTradePlayerItemLink),
        got = ReadSide(GetTradeTargetItemInfo, GetTradeTargetItemLink),
        gaveMoney = Number(GetPlayerTradeMoney and GetPlayerTradeMoney()),
        gotMoney = Number(GetTargetTradeMoney and GetTargetTradeMoney()),
        enchantGive = ours,
        enchantGet = theirs,
    }
end

local function IsEmpty(r)
    return #r.gave == 0 and #r.got == 0 and r.gaveMoney == 0 and r.gotMoney == 0
end

local function Describe(items)
    local parts = {}
    for _, item in ipairs(items) do parts[#parts + 1] = (item.link or item.name) .. " x" .. item.count end
    return #parts > 0 and table.concat(parts, ", ") or "nothing"
end

local function Snapshot(why)
    if not isOpen then return end
    local r = Read()
    -- As the trade goes through, the items leave the window and fire change events (seen in game: the player's
    -- Runecloth left first, and the trade was saved without it). A real change also resets the accept buttons,
    -- with a TRADE_ACCEPT_UPDATE right after, which reads the window again. So after an accept, only that
    -- event's reading counts.
    if accepted and why ~= "TRADE_ACCEPT_UPDATE" and last then
        ns.Debug("trade", why, "after accepting, kept the accepted reading | now gave", Describe(r.gave), "+",
            r.gaveMoney, "| got", Describe(r.got), "+", r.gotMoney)
        return
    end
    last = r
    ns.Debug("trade", why, "| gave", Describe(r.gave), "+", r.gaveMoney, "| got", Describe(r.got), "+", r.gotMoney,
        r.enchantGive and ("| ours to enchant: " .. r.enchantGive .. " with " .. tostring(r.ourEnchant)) or "",
        r.enchantGet and ("| theirs to enchant: " .. r.enchantGet .. " with " .. tostring(r.theirEnchant)) or "")
end

-------------------------------------------------------------------------------
-- Recording
-------------------------------------------------------------------------------

-- An item's value, for pricing trades: { unit, source, market } or nil.
-- The player's own records come first (the user's wish): the average price it sold for to players, else the
-- average paid, else a vendor's price; then the price source (e.g. Auctionator); then what a vendor pays.
-- Trades themselves are left out of the averages, since their prices are partly estimates.
-- Build one per use: it reads the whole history once.
function ns.TradeValuer()
    local sold, bought = {}, {}
    local function Add(list, id, copper, count)
        local a = list[id] or { copper = 0, count = 0 }
        a.copper, a.count = a.copper + copper, a.count + count
        list[id] = a
    end
    for _, char in pairs(ns.EconomyCharacters()) do
        for _, e in ipairs(char.entries or {}) do
            local count, id = e.count or 1, e.itemID or ns.ItemIDFromLink(e.link)
            if id and e.price and count > 0 then
                if e.kind == "sale" and e.source ~= "vendor" then
                    Add(sold, id, e.price, count)
                elseif e.kind == "purchase" then
                    Add(bought, id, e.price, count)
                end
            end
        end
    end
    local vendorPrices = BigLedgerDB and BigLedgerDB.vendorPrices or {}
    local cache = {}
    return function(itemID)
        if not itemID then return end
        local v = cache[itemID]
        if v == nil then
            v = false
            local market = ns.MarketPrice and ns.MarketPrice(itemID)
            if sold[itemID] then
                v = { unit = sold[itemID].copper / sold[itemID].count, source = "your sales" }
            elseif bought[itemID] then
                v = { unit = bought[itemID].copper / bought[itemID].count, source = "paid" }
            elseif vendorPrices[itemID] then
                v = { unit = vendorPrices[itemID], source = "vendor price" }
            elseif market and market > 0 then
                v = { unit = market, source = ns.PriceSourceName(), market = true }
            else
                local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
                local sellPrice = select(11, getInfo(itemID))
                if sellPrice and sellPrice > 0 then v = { unit = sellPrice, source = "vendor value" } end
            end
            cache[itemID] = v
        end
        if v then return v.unit, v.source, v.market end
    end
end

local function AddItem(out, item, price, gold, split)
    local name, cachedLink = ns.ItemInfo(item.itemID)
    ns.AddEntry({
        kind = "trade", out = out or nil, source = "trade", player = partner,
        item = item.name or name, link = item.link or cachedLink, itemID = item.itemID,
        count = item.count, price = price, split = split or nil,
        -- the part of the price paid in gold; the rest is the estimated value of items
        gold = price and gold ~= price and gold or nil,
        -- not an item: an enchant (enchanted = the item it went on); the window gives it an enchanting icon
        enchanted = item.enchanted, noItem = item.noItem,
    }, recordTime)
end

-- An enchant given or received, as a pseudo-item for pricing: it has no value of its own, so it takes the gold
-- when it's alone on its side, and a share by count otherwise.
local function EnchantItem(enchanted, enchant)
    if not enchanted then return end
    -- Named after the enchant alone, so the ledger has one row per enchant; "Enchant" when its name isn't known.
    return { name = enchant or "Enchant", count = 1, enchanted = enchanted, noItem = true }
end

-- The items on each side, with the enchants: ours went on their item (given), theirs on ours (received).
local function WithEnchant(items, enchant)
    if not enchant then return items end
    local list = { unpack(items) }
    list[#list + 1] = enchant
    return list
end

-- The value of each item (nil if unknown), of them all, and how many have one.
local function Values(items, Value)
    local values, total, known = {}, 0, 0
    for i, item in ipairs(items) do
        local unit = Value(item.itemID)
        if unit then
            values[i] = floor(unit * item.count + 0.5)
            total, known = total + values[i], known + 1
        end
    end
    return values, total, known
end

-- Items sold or bought together for gold plus items' value: each item's share of both, by its own value if
-- every item has one, else by count, in whole copper, the last taking what rounding left.
local function AddPriced(out, items, gold, value, Value)
    local total = gold + value
    if total <= 0 then
        for _, item in ipairs(items) do AddItem(out, item) end
        return
    end
    local values, _, known = Values(items, Value)
    local weights, sum = {}, 0
    for i, item in ipairs(items) do
        weights[i] = known == #items and values[i] or item.count
        if weights[i] <= 0 then weights[i] = item.count end
        sum = sum + weights[i]
    end
    local leftTotal, leftGold = total, gold
    for i, item in ipairs(items) do
        local price = i == #items and leftTotal or floor(total * weights[i] / sum + 0.5)
        local share = i == #items and leftGold or floor(gold * weights[i] / sum + 0.5)
        leftTotal, leftGold = leftTotal - price, leftGold - share
        AddItem(out, item, price, share, #items > 1)
    end
end

-- Items on the other side from the gold, valued on their own: each is sold or bought at its value, or has no
-- price if it has none.
local function AddValued(out, items, Value)
    local values = Values(items, Value)
    for i, item in ipairs(items) do AddItem(out, item, values[i], 0) end
end

-- The ledger entries for a trade. The side the gold went to is priced by what came back for it: with gold paid,
-- the items received cost the gold plus the value of the items given, which count as sold at their own value;
-- with gold received, the items given sold for the gold plus the value of the items received, which count as
-- bought at their own value. So sales minus purchases is always the gold that changed hands. Items with no
-- value get no price and count for nothing. Without items on the other side (a gift), nothing is priced.
local function RecordEntries(r)
    local net = r.gotMoney - r.gaveMoney
    local Value = ns.TradeValuer()
    local gave = WithEnchant(r.gave, EnchantItem(r.enchantGet, r.theirEnchant))
    local got = WithEnchant(r.got, EnchantItem(r.enchantGive, r.ourEnchant))
    if net > 0 and #gave > 0 then
        local _, valueGot = Values(got, Value)
        AddPriced(true, gave, net, valueGot, Value)
        AddValued(false, got, Value)
    elseif net <= 0 and #got > 0 and #gave + (-net) > 0 then
        local _, valueGave = Values(gave, Value)
        AddPriced(false, got, -net, valueGave, Value)
        AddValued(true, gave, Value)
    else
        for _, item in ipairs(gave) do AddItem(true, item) end
        for _, item in ipairs(got) do AddItem(false, item) end
        -- Gold with nothing coming back for it (a gift, a tip, a loan): one "Gold" event, out when given.
        if net ~= 0 then
            ns.AddEntry({
                kind = "trade", out = net < 0 or nil, source = "trade", player = partner, item = "Gold",
                count = 1, price = math.abs(net), goldOnly = true, noItem = true,
            }, recordTime)
        end
    end
end

local function Record(r)
    if not ns.char or IsEmpty(r) then return end
    ns.Debug("trade complete with", partner, "| gave", Describe(r.gave), "+", r.gaveMoney, "| got", Describe(r.got),
        "+", r.gotMoney)
    ns.char.trades = ns.char.trades or {}
    recordTime = time()
    table.insert(ns.char.trades, {
        time = recordTime, player = partner, pricing = PRICING, gave = r.gave, got = r.got,
        gaveMoney = r.gaveMoney > 0 and r.gaveMoney or nil, gotMoney = r.gotMoney > 0 and r.gotMoney or nil,
        enchantGive = r.enchantGive, enchantGet = r.enchantGet,
        ourEnchant = r.ourEnchant, theirEnchant = r.theirEnchant,
    })
    RecordEntries(r)
    recordTime = nil
    if ns.RefreshWindow then ns.RefreshWindow() end
end

-- Prices trades saved by an older version again, from the saved trade: their old ledger entries (same time and
-- player) go, and new ones are made with the item values known now.
local function RepriceTrades()
    if not (ns.char and ns.char.trades) then return end
    local entries = ns.char.entries
    for _, t in ipairs(ns.char.trades) do
        if (t.pricing or 0) < PRICING and t.time then
            for i = #entries, 1, -1 do
                local e = entries[i]
                if e.kind == "trade" and e.time == t.time and e.player == t.player then table.remove(entries, i) end
            end
            partner, recordTime = t.player, t.time
            RecordEntries({
                gave = t.gave or {}, got = t.got or {}, gaveMoney = t.gaveMoney or 0, gotMoney = t.gotMoney or 0,
                enchantGive = t.enchantGive, enchantGet = t.enchantGet,
                ourEnchant = t.ourEnchant, theirEnchant = t.theirEnchant,
            })
            t.pricing = PRICING
            ns.Debug("trade repriced:", t.player, date("%m-%d %H:%M", t.time))
        end
    end
    partner, recordTime = nil, nil
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

-- The other player's full name. On WoW Forever characters have a surname, which the name APIs give as the second
-- part (where retail has the realm), so it's "Name Surname". Tried in turn: UnitName's second part, UnitFullName's,
-- and the trade window's name text, which may already hold both. The debug log shows what each gave.
local function PartnerName()
    local function Part(v) return SlotText(v) end
    local ok, name, second = pcall(UnitName, "npc")
    name, second = ok and Part(name) or nil, ok and Part(second) or nil
    local okFull, _, fullSecond = pcall(UnitFullName, "npc")
    fullSecond = okFull and Part(fullSecond) or nil
    local text = TradeFrameRecipientNameText and Part(TradeFrameRecipientNameText:GetText())
    ns.Debug("trade partner: UnitName", name, second, "| UnitFullName second", fullSecond, "| window", text)
    local surname = second or fullSecond
    if name and surname and surname ~= GetRealmName() then return name .. " " .. surname end
    if text and name and text:find(name, 1, true) then return text end
    return name or text
end

local function OnShow()
    session = session + 1
    isOpen, last, accepted, castEnchant = true, nil, false, nil
    partner = PartnerName()
    Snapshot("opened with " .. tostring(partner))
end

local function OnClosed()
    if not isOpen then return end
    isOpen = false
    local ending = session
    -- "Trade complete." can come just after the window closes.
    C_Timer.After(CLOSE_GRACE, function()
        if session == ending then last = nil end
    end)
end

local function OnMessage(msg)
    if msg ~= ERR_TRADE_COMPLETE or not last then return end
    local r = last
    last = nil
    Record(r)
end

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
    local ok, err = pcall(function(...)
        if event == "PLAYER_ENTERING_WORLD" then
            -- Once per session, after every addon (and Auctionator's prices) has loaded.
            frame:UnregisterEvent("PLAYER_ENTERING_WORLD")
            RepriceTrades()
        elseif event == "TRADE_SHOW" then
            OnShow()
        elseif event == "TRADE_CLOSED" then
            OnClosed()
        elseif event == "UI_INFO_MESSAGE" then
            local _, msg = ...
            if Readable(msg) then OnMessage(msg) end
        elseif event == "CHAT_MSG_SYSTEM" then
            local msg = ...
            if Readable(msg) then OnMessage(msg) end
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            -- Enchanting their item: the enchant's name, in case the slot doesn't give it.
            local unit, _, spellID = ...
            if isOpen and unit == "player" and Readable(spellID) then
                local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
                    or (GetSpellInfo and GetSpellInfo(spellID))
                if SlotText(name) then
                    castEnchant = name
                    if last and last.enchantGet and not last.theirEnchant then last.theirEnchant = name end
                    ns.Debug("trade: cast", name, spellID)
                    Snapshot(event)
                end
            end
        elseif event == "TRADE_REQUEST_CANCEL" then
            ns.Debug("trade cancelled")
            last = nil
        else
            if event == "TRADE_ACCEPT_UPDATE" then
                local player, target = ...
                accepted = Number(player) == 1 or Number(target) == 1
                ns.Debug("trade accept", player, target)
            end
            Snapshot(event)
        end
    end, ...)
    if not ok then ns.Debug("error in", event, err) end
end)
for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "TRADE_SHOW", "TRADE_CLOSED", "TRADE_UPDATE", "TRADE_PLAYER_ITEM_CHANGED",
    "TRADE_TARGET_ITEM_CHANGED", "TRADE_MONEY_CHANGED", "PLAYER_TRADE_MONEY", "TRADE_ACCEPT_UPDATE",
    "TRADE_REQUEST_CANCEL", "UI_INFO_MESSAGE", "CHAT_MSG_SYSTEM", "UNIT_SPELLCAST_SUCCEEDED" }) do
    pcall(frame.RegisterEvent, frame, event)
end
