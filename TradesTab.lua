-- The Trades tab: every trade with another player in the selected period (char.trades, saved by Trade.lua), with
-- what went each way and an estimate of what it was worth. Loaded after DisenchantingTab.lua; LedgerWindow.lua
-- shows the tab and shares its helpers in ns.ui.
--
-- An item's value comes from ns.TradeValuer (Trade.lua): the player's own sales, purchases or vendor prices first,
-- then the price source (e.g. Auctionator), then what a vendor pays for it, else unknown. A trade's
-- net value is what was received minus what was given, gold and items together.
-- Items without a value are left out of it.

local _, ns = ...
local ui = ns.ui

local Tab = {}
ns.TradesTab = Tab

local APPROX = "|cffa0a0a0~|r"  -- before amounts that use the price source's prices

-- x offset inside the row, width, justification, sort key (as in LedgerWindow.lua)
local COLUMNS = {
    { text = "When", x = 0, width = 78, justify = "LEFT", sort = "time" },
    { text = "Gave", x = 82, width = 245, justify = "LEFT" },
    { text = "Received", x = 331, width = 245, justify = "LEFT" },
    { text = "Net", x = 580, width = 110, justify = "RIGHT", sort = "value" },
    { text = "Trader", x = 702, width = 103, justify = "LEFT", sort = "player" },
}

local TOTAL_COLUMNS = {
    { x = 6, width = 140, justify = "LEFT" },
    { x = 150, width = 220, justify = "LEFT" },
    { x = 385, width = 210, justify = "LEFT" },
    { x = 600, width = 205, justify = "RIGHT" },
}

local page, listFrame, scroll, content, totals
local headerButtons, rows = {}, {}
local Open  -- opens a trade's page, or the list for nil (below)

local function Grey(text) return "|cffa0a0a0" .. text .. "|r" end

-------------------------------------------------------------------------------
-- Values
-------------------------------------------------------------------------------

-- Adds up one side's items: value, how many have no value, and whether any value is the price source's.
local function SideValue(items, Value)
    local value, unpriced, market = 0, 0, false
    for _, item in ipairs(items or {}) do
        local unit, _, isMarket = Value(item.itemID)
        if unit then
            value = value + unit * item.count
            market = market or isMarket
        else
            unpriced = unpriced + 1
        end
    end
    return value, unpriced, market
end

local function Matches(t)
    for _, items in ipairs({ t.gave or {}, t.got or {} }) do
        for _, item in ipairs(items) do
            if ui.MatchesFilter({ itemID = item.itemID, item = item.name, link = item.link }) then return true end
        end
    end
    -- Enchants and gold, for the "Enchants" and "Gold" categories.
    local enchanted = t.enchantGet or t.enchantGive
    if enchanted and ui.MatchesFilter({ enchanted = enchanted, item = t.theirEnchant or t.ourEnchant or "Enchant" }) then
        return true
    end
    if ui.HasCategory() then
        local gold = (t.gaveMoney or 0) > 0 or (t.gotMoney or 0) > 0
        return gold and ui.MatchesFilter({ goldOnly = true, item = "Gold" })
    end
    local text = ui.SearchText()
    if text == "" then return true end
    for _, field in ipairs({ "player", "ourEnchant", "theirEnchant", "enchantGive", "enchantGet" }) do
        if t[field] and t[field]:lower():find(text, 1, true) then return true end
    end
    return false
end

-- A trade's values: { trade, time, player, gold, gaveValue, gotValue, given, received, value, unpriced, market }.
-- given/received: gold and items' value of each side; value: the net value.
local function Evaluate(t, Value)
    local gaveValue, gaveUnpriced, gaveMarket = SideValue(t.gave, Value)
    local gotValue, gotUnpriced, gotMarket = SideValue(t.got, Value)
    local given, received = (t.gaveMoney or 0) + gaveValue, (t.gotMoney or 0) + gotValue
    return {
        trade = t, time = t.time, player = (t.player or "?"):lower(),
        gold = (t.gotMoney or 0) - (t.gaveMoney or 0), gaveValue = gaveValue, gotValue = gotValue,
        given = given, received = received, value = received - given,
        unpriced = gaveUnpriced + gotUnpriced, market = gaveMarket or gotMarket,
    }
end

-- The trades in the period, with their values (Evaluate), the character's table (char) and, with all characters
-- shown, its name (owner).
local function Trades()
    local since, till = ui.PeriodRange(ui.CurrentPeriod())
    local chars = ui.Settings().allChars and ns.EconomyCharacters() or { [""] = ns.char }
    local Value = ns.TradeValuer()
    local list = {}
    for key, char in pairs(chars) do
        for _, t in ipairs(char.trades or {}) do
            if ns.InRange(t.time, since, till) and Matches(t) then
                local n = Evaluate(t, Value)
                n.char, n.owner = char, key ~= "" and key:match("^[^-]+") or nil
                list[#list + 1] = n
            end
        end
    end
    return list, Value
end

-- The traded items, as entries for the category menu.
function Tab.Items()
    local entries = {}
    local chars = ui.Settings().allChars and ns.EconomyCharacters() or { [""] = ns.char }
    for _, char in pairs(chars) do
        for _, t in ipairs(char.trades or {}) do
            for _, items in ipairs({ t.gave or {}, t.got or {} }) do
                for _, item in ipairs(items) do
                    entries[#entries + 1] = { time = t.time, itemID = item.itemID, item = item.name, link = item.link }
                end
            end
            if t.enchantGet or t.enchantGive then
                entries[#entries + 1] = { time = t.time, enchanted = t.enchantGet or t.enchantGive }
            end
            if (t.gaveMoney or 0) > 0 or (t.gotMoney or 0) > 0 then
                entries[#entries + 1] = { time = t.time, goldOnly = true }
            end
        end
    end
    return entries
end

-------------------------------------------------------------------------------
-- Text
-------------------------------------------------------------------------------

-- "5g, [Linen Cloth] x20", or a dash for nothing.
-- An enchant given or received: "Enchant Bracer - Minor Stamina on [item]", or "Enchant on [item]" when its
-- name isn't known. enchanted: the item in the enchant slot; enchant: the enchant's name.
local function EnchantText(enchanted, enchant)
    if not enchanted then return end
    return "|cff1eff00" .. (enchant or "Enchant") .. "|r" .. Grey(" on " .. enchanted)
end

-- The enchant each side gave: ours went on their item, theirs on ours.
local function GaveEnchant(t) return EnchantText(t.enchantGet, t.theirEnchant) end
local function GotEnchant(t) return EnchantText(t.enchantGive, t.ourEnchant) end

local function SideText(items, money, enchant)
    local parts = {}
    if money and money > 0 then parts[1] = ns.Money(money) end
    if enchant then parts[#parts + 1] = enchant end
    for _, item in ipairs(items or {}) do
        parts[#parts + 1] = (item.link or item.name or "?") .. (item.count > 1 and (" x" .. item.count) or "")
    end
    return #parts > 0 and table.concat(parts, ", ") or ui.DASH
end

local function ValueText(n)
    return (n.market and APPROX or "") .. ui.SignedMoney(n.value) .. (n.unpriced > 0 and Grey(" + ?") or "")
end


local function AddSide(label, items, money, Value, enchant)
    GameTooltip:AddLine(label, 1, 0.82, 0)
    if money and money > 0 then GameTooltip:AddDoubleLine("Gold", ns.ExactMoney(money), 1, 1, 1, 1, 1, 1) end
    if enchant then GameTooltip:AddDoubleLine(enchant, Grey("no value"), 1, 1, 1, 1, 1, 1) end
    for _, item in ipairs(items or {}) do
        local unit, source, market = Value(item.itemID)
        GameTooltip:AddDoubleLine((item.link or item.name or "?") .. (item.count > 1 and (" x" .. item.count) or ""),
            unit and (Grey(source) .. "  " .. (market and APPROX or "") .. ns.Money(unit * item.count)) or Grey("no value"),
            1, 1, 1, 1, 1, 1)
    end
    if not (money and money > 0) and #(items or {}) == 0 and not enchant then GameTooltip:AddLine("Nothing", 0.65, 0.65, 0.65) end
end

local function ShowTooltip(row)
    local n = row.trade
    if not n then return end
    local t = n.trade
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip:SetText("Trade with " .. (t.player or "?"))
    GameTooltip:AddDoubleLine(date("%Y-%m-%d %H:%M", t.time), n.owner or "", 0.65, 0.65, 0.65, 0.65, 0.65, 0.65)
    GameTooltip:AddLine(" ")
    AddSide("You gave", t.gave, t.gaveMoney, row.Value, GaveEnchant(t))
    GameTooltip:AddLine(" ")
    AddSide("You received", t.got, t.gotMoney, row.Value, GotEnchant(t))
    GameTooltip:AddLine(" ")
    GameTooltip:AddDoubleLine("Value given", ns.Money((t.gaveMoney or 0) + n.gaveValue), 0.65, 0.65, 0.65, 1, 1, 1)
    GameTooltip:AddDoubleLine("Value received", ns.Money((t.gotMoney or 0) + n.gotValue), 0.65, 0.65, 0.65, 1, 1, 1)
    GameTooltip:AddDoubleLine("Net value", ValueText(n), 1, 0.82, 0, 1, 1, 1)
    if n.unpriced > 0 then GameTooltip:AddLine(format("%d without a value, not counted", n.unpriced), 0.65, 0.65, 0.65) end
    GameTooltip:Show()
end

-------------------------------------------------------------------------------
-- List
-------------------------------------------------------------------------------

local function CreateRow(i)
    local row = ui.CreateRowFrame(content, i)
    row.cells = ui.CreateCells(row, COLUMNS)
    row:SetScript("OnEnter", ShowTooltip)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        if self.trade then Open(self.trade.trade, self.trade.char) end
    end)
    rows[i] = row
    return row
end

local function Sort(list, key, desc)
    table.sort(list, function(a, b)
        local va, vb = a[key], b[key]
        if va ~= vb then
            if desc then return va > vb end
            return va < vb
        end
        return a.time > b.time
    end)
end

local function RefreshList()
    local s = ui.Settings()
    local sort, desc = s.tradeSort or "time", s.tradeDesc ~= false
    local list, Value = Trades()
    Sort(list, sort, desc)
    for _, h in ipairs(headerButtons) do
        local default = h.sort == "time" and sort == "time" and desc
        h.label:SetText(h.text .. ((h.sort == sort and not default) and (desc and " |cffffd100v|r" or " |cffffd100^|r") or ""))
    end

    local timeOnly = ui.CurrentPeriod() == "today"
    local gold, items, value, unpriced, market, players = 0, 0, 0, 0, false, {}
    for i, n in ipairs(list) do
        local t = n.trade
        local row = rows[i] or CreateRow(i)
        row.trade, row.Value = n, Value
        row.cells[1]:SetText(date(timeOnly and "%H:%M" or "%m-%d %H:%M", t.time))
        row.cells[2]:SetText(SideText(t.gave, t.gaveMoney, GaveEnchant(t)))
        row.cells[3]:SetText(SideText(t.got, t.gotMoney, GotEnchant(t)))
        row.cells[4]:SetText(ValueText(n))
        row.cells[5]:SetText((t.player or "?") .. (n.owner and ("  " .. Grey(n.owner)) or ""))
        row:Show()
        gold = gold + n.gold
        items = items + n.gotValue - n.gaveValue
        value = value + n.value
        unpriced = unpriced + n.unpriced
        market = market or n.market
        players[n.player] = true
    end
    for i = #list + 1, #rows do
        rows[i]:Hide()
        rows[i].trade = nil
    end
    content:SetHeight(max(1, #list * ui.ROW_HEIGHT))

    local function Label(text) return "|cffffd100" .. text .. "|r  " end
    local cells = totals.cells
    cells[1]:SetText(Label("Trades") .. #list)
    cells[2]:SetText(Label("Gold") .. ui.SignedMoney(gold))
    cells[3]:SetText(Label("Items") .. (market and APPROX or "") .. ui.SignedMoney(items))
    cells[4]:SetText(Label("Net value") .. (market and APPROX or "") .. ui.SignedMoney(value))

    local count = 0
    for _ in pairs(players) do count = count + 1 end
    local stats = { format("%d %s with %d %s", #list, #list == 1 and "trade" or "trades", count,
        count == 1 and "player" or "players") }
    if unpriced > 0 then stats[#stats + 1] = format("%d items without a value, not counted", unpriced) end
    if market then stats[#stats + 1] = ns.ScannedNote() end
    return #list == 0 and "No trades with other players in this period." or nil, table.concat(stats, "    ")
end

-------------------------------------------------------------------------------
-- Trade page: what went each way, what the trade did in the ledger, and every trade with the same player
-------------------------------------------------------------------------------

local ENCHANT_ICON = "Interface\\Icons\\Trade_Engraving"
local GOLD_ICON = "Interface\\Icons\\INV_Misc_Coin_01"
local HALF = 405  -- where the "You received" half starts

-- A half row: icon, name, value.
local HALF_COLUMNS = {
    { x = 0, width = 245, justify = "LEFT", icon = true },
    { x = 250, width = 145, justify = "RIGHT" },
}

-- A full row: label or event, item or what was given, how it was priced or received, amount. It starts an icon's
-- width in, lined up with the item names of the halves; the third column lines up with "You received".
local FULL_COLUMNS = {
    { x = 24, width = 96, justify = "LEFT" },
    { x = 125, width = 275, justify = "LEFT" },
    { x = 405, width = 265, justify = "LEFT" },
    { x = 675, width = 130, justify = "RIGHT" },
}

local tradePage
local open        -- { trade, char, owner } of the trade shown, or nil for the list
local pageRows = {}

Open = function(t, char)
    if t then
        local owner
        for key, c in pairs(ns.EconomyCharacters()) do
            if c == char and c ~= ns.char then owner = key:match("^[^-]+") end
        end
        open = { trade = t, char = char or ns.char, owner = owner }
    else
        open = nil
    end
    GameTooltip:Hide()
    if tradePage then tradePage.scroll:SetVerticalScroll(0) end
    ns.RefreshWindow()
end

-- Lines for one side: { icon, text, value, itemID, link, tip = { { left, right }, ... } }.
local function SideLines(items, money, enchanted, enchant, Value)
    local lines = {}
    if money and money > 0 then
        lines[#lines + 1] = { icon = GOLD_ICON, text = "Gold", value = ns.Money(money), gold = money }
    end
    if enchanted then
        lines[#lines + 1] = { icon = ENCHANT_ICON, text = EnchantText(enchanted, enchant), value = Grey("no value"),
            tip = { { "Enchanted", enchanted } } }
    end
    for _, item in ipairs(items or {}) do
        local unit, source, market = Value(item.itemID)
        lines[#lines + 1] = {
            icon = item.itemID and ui.Icon({ itemID = item.itemID }) or nil,
            text = (item.link or item.name or "?") .. (item.count > 1 and (" x" .. item.count) or ""),
            value = unit and ((market and APPROX or "") .. ns.Money(unit * item.count)) or Grey("no value"),
            itemID = item.itemID, link = item.link,
            tip = unit and { { "Value each", ns.Money(unit) }, { "Value from", source } } or { { "Value", "unknown" } },
        }
    end
    return lines
end

local function ShowHalfTooltip(half)
    local line = half.line
    if not line then return end
    GameTooltip:SetOwner(half, "ANCHOR_RIGHT")
    if line.link then
        GameTooltip:SetHyperlink(line.link)
    elseif line.itemID then
        GameTooltip:SetItemByID(line.itemID)
    else
        GameTooltip:SetText(line.text)
    end
    for _, pair in ipairs(line.tip or {}) do
        GameTooltip:AddDoubleLine(pair[1], pair[2], 0.65, 0.65, 0.65, 1, 1, 1)
    end
    GameTooltip:Show()
end

local function OnHalfClick(half)
    local line = half.line
    if not (line and line.itemID) then return end
    if IsModifiedClick("CHATLINK") then
        ui.LinkInChat(line.link or select(2, ns.ItemInfo(line.itemID)))
    elseif not (IsControlKeyDown() and ns.OpenCraft(line.itemID)) then
        ui.OpenIngredient(line.itemID, nil, "trades")
    end
end

local function CreateHalf(row, x)
    local half = CreateFrame("Button", nil, row)
    half:SetPoint("TOPLEFT", x, 0)
    half:SetSize(HALF - 10, ui.ROW_HEIGHT)
    half.icon = half:CreateTexture(nil, "ARTWORK")
    half.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    half.icon:SetPoint("LEFT", 2, 0)
    half.cells = ui.CreateCells(half, HALF_COLUMNS)
    half:SetScript("OnEnter", ShowHalfTooltip)
    half:SetScript("OnLeave", GameTooltip_Hide)
    half:SetScript("OnClick", OnHalfClick)
    return half
end

local function CreatePageRow(i)
    local row = ui.CreateRowFrame(tradePage.content, i)
    row.left, row.right = CreateHalf(row, 0), CreateHalf(row, HALF)
    row.cells = ui.CreateCells(row, FULL_COLUMNS)
    -- Lines over and under the net value, across the whole row.
    row.marks = {}
    for _, edge in ipairs({ "TOP", "BOTTOM" }) do
        local line = row:CreateTexture(nil, "ARTWORK")
        line:SetColorTexture(1, 0.82, 0, 0.5)
        line:SetHeight(1)
        line:SetPoint(edge .. "LEFT", 0, 0)
        line:SetPoint(edge .. "RIGHT", 0, 0)
        line:Hide()
        row.marks[#row.marks + 1] = line
    end
    row:SetScript("OnEnter", function(self)
        if self.tip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.tip)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        if self.openTrade then
            Open(self.openTrade, self.openChar)
        elseif self.itemID then
            if IsModifiedClick("CHATLINK") then
                ui.LinkInChat(self.link or select(2, ns.ItemInfo(self.itemID)))
            else
                ui.OpenIngredient(self.itemID, nil, "trades")
            end
        end
    end)
    pageRows[i] = row
    return row
end

local function SetHalf(half, line)
    half.line = line
    half:SetShown(line ~= nil)
    if not line then return end
    half.icon:SetShown(line.icon ~= nil)
    if line.icon then half.icon:SetTexture(line.icon) end
    half.cells[1]:SetText(line.text or "")
    half.cells[2]:SetText(line.value or "")
end

-- What a ledger entry did: "Sold"/"Bought"/"Gave"/"Received", the amount it added to the profit, and how its price
-- was made up.
local function LedgerLine(e)
    local kind = ns.MoneyKind(e)
    local event = kind == "sale" and "|cff40ff40Sold|r" or kind == "purchase" and "|cffff8040Bought|r"
        or (e.out and "|cffffd040Gave|r" or "|cffffd040Received|r")
    if e.goldOnly then event = e.out and "|cffff8040Gave gold|r" or "|cff40ff40Got gold|r" end
    local how
    if not e.price then
        how = Grey("no price: nothing of known value the other way")
    elseif e.gold then
        how = ns.Money(e.gold) .. " gold + " .. APPROX .. ns.Money(e.price - e.gold) .. " in items"
    else
        how = "gold"
    end
    if e.split then how = how .. Grey("  (share)") end
    local amount = e.price and ui.SignedMoney(kind == "sale" and e.price or -e.price) or ui.DASH
    return event, how, amount
end

local function RefreshTrade()
    local t, char = open.trade, open.char
    local Value = ns.TradeValuer()
    local n = Evaluate(t, Value)
    tradePage.title:SetText("Trade with " .. (t.player or "?"))
    tradePage.when:SetText(Grey(date("%Y-%m-%d %H:%M", t.time) .. (open.owner and ("  " .. open.owner) or "")))

    local count = 0
    local function NextRow()
        count = count + 1
        local row = pageRows[count] or CreatePageRow(count)
        row.tip, row.openTrade, row.openChar, row.itemID, row.link = nil, nil, nil, nil, nil
        SetHalf(row.left, nil)
        SetHalf(row.right, nil)
        for _, cell in ipairs(row.cells) do cell:SetText("") end
        for _, line in ipairs(row.marks) do line:Hide() end
        row:Show()
        return row
    end
    local function Full(...)
        local row = NextRow()
        for c = 1, #FULL_COLUMNS do row.cells[c]:SetText((select(c, ...)) or "") end
        return row
    end
    local function Heading(text) Full("|cffffd100" .. text .. "|r") end

    -- What went each way, side by side.
    local gave = SideLines(t.gave, t.gaveMoney, t.enchantGet, t.theirEnchant, Value)
    local got = SideLines(t.got, t.gotMoney, t.enchantGive, t.ourEnchant, Value)
    for i = 1, max(#gave, #got, 1) do
        local row = NextRow()
        SetHalf(row.left, gave[i] or (i == 1 and { text = Grey("nothing") }) or nil)
        SetHalf(row.right, got[i] or (i == 1 and { text = Grey("nothing") }) or nil)
    end
    local row = NextRow()
    local approx = n.market and APPROX or ""
    SetHalf(row.left, { text = "|cffffd100Total given|r", value = approx .. ns.Money(n.given) })
    SetHalf(row.right, { text = "|cffffd100Total received|r", value = approx .. ns.Money(n.received) })
    NextRow()
    local net = Full("|cffffd100Net value|r", "", "", ValueText(n))
    for _, line in ipairs(net.marks) do line:Show() end

    -- The ledger events it made.
    NextRow()
    Heading("In the ledger")
    local any = false
    for _, e in ipairs(char.entries or {}) do
        if e.kind == "trade" and e.time == t.time and e.player == t.player then
            local event, how, amount = LedgerLine(e)
            local r = Full(event, (e.link or ns.EntryName(e) or "?") .. ((e.count or 1) > 1 and (" x" .. e.count) or ""),
                how, amount)
            r.itemID, r.link = e.itemID, e.link
            any = true
        end
    end
    if not any then Full("", Grey("none yet: an older trade, priced at the next login")) end

    -- Every trade with this player.
    NextRow()
    Heading("With " .. (t.player or "?"))
    local history = {}
    local chars = ui.Settings().allChars and ns.EconomyCharacters() or { [""] = ns.char }
    for _, c in pairs(chars) do
        for _, other in ipairs(c.trades or {}) do
            if other.player == t.player then history[#history + 1] = { trade = other, char = c } end
        end
    end
    table.sort(history, function(a, b) return a.trade.time > b.trade.time end)
    local goldGiven, goldGot, net = 0, 0, 0
    for _, h in ipairs(history) do
        local o = h.trade
        local m = Evaluate(o, Value)
        local current = o == t
        local when = date("%m-%d %H:%M", o.time)
        local r = Full(current and ("|cffffd100" .. when .. "|r") or when,
            SideText(o.gave, o.gaveMoney, GaveEnchant(o)), SideText(o.got, o.gotMoney, GotEnchant(o)), ValueText(m))
        if not current then r.openTrade, r.openChar = o, h.char end
        goldGiven, goldGot, net = goldGiven + (o.gaveMoney or 0), goldGot + (o.gotMoney or 0), net + m.value
    end
    Full(format("|cffffd100%d %s|r", #history, #history == 1 and "trade" or "trades"),
        "Gold given " .. ns.Money(goldGiven), "Gold received " .. ns.Money(goldGot), ui.SignedMoney(net))

    for i = count + 1, #pageRows do pageRows[i]:Hide() end
    tradePage.content:SetHeight(max(1, count * ui.ROW_HEIGHT))
    return nil, n.unpriced > 0 and format("%d without a value, not counted", n.unpriced)
        or (n.market and ns.ScannedNote() or "")
end

local function CreateTradePage(barX, barY, headerY)
    tradePage = CreateFrame("Frame", nil, page)
    tradePage:SetAllPoints(page)
    local bar = CreateFrame("Frame", nil, tradePage)
    bar:SetPoint("TOPLEFT", barX, barY)
    bar:SetSize(ui.WIDTH - 12 - barX, 24)
    local back = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    back:SetSize(72, 22)
    back:SetPoint("LEFT")
    back:SetText("Back")
    back:SetScript("OnClick", function() Open(nil) end)
    tradePage.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    tradePage.title:SetPoint("LEFT", back, "RIGHT", 12, 0)
    tradePage.when = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    tradePage.when:SetPoint("LEFT", tradePage.title, "RIGHT", 12, 0)
    for _, h in ipairs({ { "You gave", 0 }, { "You received", HALF } }) do
        local label = tradePage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("TOPLEFT", 14 + h[2], headerY)
        label:SetText(h[1])
    end
    tradePage.scroll, tradePage.content = ui.CreateScrollList(headerY, tradePage)
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

function Tab.Create(frame, barX, barY, headerY)
    page = CreateFrame("Frame", nil, frame)
    page:SetAllPoints(frame)
    listFrame = CreateFrame("Frame", nil, page)
    listFrame:SetAllPoints(page)
    for _, col in ipairs(COLUMNS) do
        local h = CreateFrame("Button", nil, listFrame)
        h:SetSize(col.width, 18)
        h:SetPoint("TOPLEFT", 14 + col.x, headerY)
        h.label = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        h.label:SetAllPoints()
        h.label:SetJustifyH(col.justify)
        h.label:SetWordWrap(false)
        h.label:SetText(col.text)
        h.text, h.sort = col.text, col.sort
        if col.sort then
            h:SetScript("OnClick", function()
                local s = ui.Settings()
                -- By default the newest trade is on top.
                s.tradeSort, s.tradeDesc = ui.NextSorting(s.tradeSort or "time", s.tradeDesc ~= false,
                    col.sort, col.sort ~= "player", "time", true)
                ns.RefreshWindow()
            end)
            headerButtons[#headerButtons + 1] = h
        end
    end
    scroll, content = ui.CreateScrollList(headerY, listFrame)
    totals = ui.CreateTotals(TOTAL_COLUMNS, listFrame)
    CreateTradePage(barX, barY, headerY)
    page:Hide()
end

function Tab.SetShown(shown)
    page:SetShown(shown)
end

function Tab.ScrollToTop()
    scroll:SetVerticalScroll(0)
end

-- Whether a trade's page is open, which has no filters.
function Tab.InTrade()
    return open ~= nil
end

function Tab.Reset()
    open = nil
end

-- Returns the text for an empty list (or nil) and the line at the bottom of the window.
function Tab.Refresh()
    listFrame:SetShown(not open)
    tradePage:SetShown(open ~= nil)
    if open then return RefreshTrade() end
    return RefreshList()
end
