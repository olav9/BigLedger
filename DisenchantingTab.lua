-- The Disenchanting tab: every item disenchanted in the selected period, with what it cost and what its
-- materials are worth. Clicking one opens its page: the materials, and the numbers per item. Loaded after
-- CraftingTab.lua; LedgerWindow.lua shows the tab and shares its helpers in ns.ui.

local _, ns = ...
local ui = ns.ui

local Tab = {}
ns.DisenchantingTab = Tab

local APPROX = "|cffa0a0a0~|r"  -- before amounts that use scanned prices

-- x offset inside the row, width, justification, sort key (as in LedgerWindow.lua)
local COLUMNS = {
    { text = "Item", x = 0, width = 190, justify = "LEFT", sort = "item", icon = true },
    { text = "Destroyed", x = 192, width = 76, justify = "RIGHT", sort = "count" },
    { text = "Cost", x = 270, width = 100, justify = "RIGHT", sort = "cost" },
    { text = "Materials", x = 385, width = 200, justify = "LEFT" },
    { text = "Value", x = 590, width = 105, justify = "RIGHT", sort = "worth" },
    { text = "Profit", x = 697, width = 108, justify = "RIGHT", sort = "profit" },
}

local TOTAL_COLUMNS = {
    { x = 6, width = 140, justify = "LEFT" },
    { x = 150, width = 220, justify = "LEFT" },
    { x = 385, width = 210, justify = "LEFT" },
    { x = 600, width = 205, justify = "RIGHT" },
}

local ITEM_COLUMNS = {
    { text = "Material", x = 0, width = 250, justify = "LEFT", icon = true },
    { text = "Count", x = 255, width = 60, justify = "RIGHT" },
    { text = "Per item", x = 320, width = 75, justify = "RIGHT" },
    { text = "Each", x = 400, width = 125, justify = "RIGHT" },
    { text = "Price from", x = 545, width = 100, justify = "LEFT" },
    { text = "Value", x = 650, width = 155, justify = "RIGHT" },
}

local page, list, itemPage
local headerButtons, rows, itemRows = {}, {}, {}
local open  -- name of the item on the item page, or nil for the list

local function Grey(text) return "|cffa0a0a0" .. text .. "|r" end

local function Items()
    local since, till = ui.PeriodRange(ui.CurrentPeriod())
    return ns.Disenchants(since, till, ui.Settings().allChars)
end

-- The disenchants as entries, for the category menu.
function Tab.Items()
    local entries = {}
    for _, e in ipairs(ui.SourceEntries(ui.Settings().allChars)) do
        if e.kind == "disenchant" then entries[#entries + 1] = e end
    end
    return entries
end

local function Worth(n)
    if n.unpriced > 0 and n.worth == 0 then return Grey("unknown") end
    return (n.market and APPROX or "") .. ns.Money(n.worth) .. (n.unpriced > 0 and Grey(" + ?") or "")
end

local function Profit(n, share)
    if not n.profit then return ui.DASH end
    return (n.market and APPROX or "") .. ui.SignedMoney(n.profit / (share or 1))
end

-------------------------------------------------------------------------------
-- List
-------------------------------------------------------------------------------

local function Open(name)
    open = name
    GameTooltip:Hide()
    itemPage.scroll:SetVerticalScroll(0)
    ns.RefreshWindow()
end

local function CreateIconRow(parent, i, columns)
    local row = ui.CreateRowFrame(parent, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = ui.CreateCells(row, columns)
    row:SetScript("OnLeave", GameTooltip_Hide)
    return row
end

local function CreateRow(i)
    local row = CreateIconRow(list.content, i, COLUMNS)
    row:SetScript("OnEnter", function(self)
        local n = self.item
        if not n then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(n.link or n.name)
        GameTooltip:AddDoubleLine("Cost", n.paid and (Grey(n.costSource) .. "  " .. ns.Money(n.cost)) or Grey("no price"),
            1, 0.82, 0, 1, 1, 1)
        for _, m in ipairs(n.materials) do
            GameTooltip:AddDoubleLine(ns.MaterialsText({ m }),
                m.unit and (Grey(m.source) .. "  " .. ns.Money(m.unit * m.count)) or Grey("no price"), 1, 1, 1, 1, 1, 1)
        end
        GameTooltip:Show()
    end)
    row:SetScript("OnClick", function(self)
        local n = self.item
        if not n then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(n.link)
        elseif not (IsControlKeyDown() and ns.OpenCraft(n.itemID)) then
            Open(n.name)
        end
    end)
    rows[i] = row
    return row
end

local function RefreshList()
    local s = ui.Settings()
    local sort, desc = s.disenchantSort or "recent", s.disenchantDesc ~= false
    local items = Items()
    ui.SortList(items, sort, desc)
    for _, h in ipairs(headerButtons) do
        h.label:SetText(h.text .. (h.sort == sort and (desc and " |cffffd100v|r" or " |cffffd100^|r") or ""))
    end

    local count, cost, worth, profit, vendor, free, unpriced, market = 0, 0, 0, 0, 0, 0, 0, false
    for i, n in ipairs(items) do
        local row = rows[i] or CreateRow(i)
        row.item = n
        row.icon:SetTexture(ui.Icon(n))
        row.cells[1]:SetText(n.link or n.name)
        row.cells[2]:SetText(ui.CountText(n.count))
        row.cells[3]:SetText(n.paid and ns.Money(n.cost) or Grey("no price"))
        row.cells[4]:SetText(ns.MaterialsText(n.materials))
        row.cells[5]:SetText(Worth(n))
        row.cells[6]:SetText(Profit(n))
        row:Show()
        count, cost, worth = count + n.count, cost + n.cost, worth + n.worth
        profit = profit + (n.profit or 0)
        if n.costSource == "vendor value" then vendor = vendor + 1 end
        if not n.paid then free = free + 1 end
        if not n.profit then unpriced = unpriced + 1 end
        market = market or n.market
    end
    for i = #items + 1, #rows do
        rows[i]:Hide()
        rows[i].item = nil
    end
    list.content:SetHeight(max(1, #items * ui.ROW_HEIGHT))

    local function Label(text) return "|cffffd100" .. text .. "|r  " end
    local cells = list.totals.cells
    cells[1]:SetText(Label("Destroyed") .. count)
    cells[2]:SetText(Label("Cost") .. ns.Money(cost))
    cells[3]:SetText(Label("Materials") .. ns.Money(worth))
    cells[4]:SetText(Label("Profit (est.)") .. ui.SignedMoney(profit))

    local stats = { format("%d disenchanted %s", #items, #items == 1 and "item" or "items") }
    if vendor > 0 then stats[#stats + 1] = format("%d not bought, cost is the vendor value", vendor) end
    if free > 0 then stats[#stats + 1] = format("%d without a cost, counted as free", free) end
    if unpriced > 0 then stats[#stats + 1] = format("%d with materials without a price, not in the profit", unpriced) end
    if market then stats[#stats + 1] = ns.ScannedNote() end
    return #items == 0 and "No disenchanted items to show in this period." or nil, table.concat(stats, "    ")
end

-------------------------------------------------------------------------------
-- Item page
-------------------------------------------------------------------------------

local function CreateItemRow(i)
    local row = CreateIconRow(itemPage.content, i, ITEM_COLUMNS)
    row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    end)
    row:SetScript("OnClick", function(self)
        if not self.itemID then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(select(2, ns.ItemInfo(self.itemID)))
        else
            ui.OpenIngredient(self.itemID, nil, "disenchanting")
        end
    end)
    itemRows[i] = row
    return row
end

local function RefreshItem()
    local n
    for _, item in ipairs(Items()) do
        if item.name == open then n = item end
    end
    itemPage.item = n or itemPage.item
    local shown = itemPage.item
    itemPage.icon:SetTexture(ui.Icon(shown or {}))
    itemPage.title:SetText(shown and shown.link or open)

    local count = 0
    local function AddRow(itemID, ...)
        count = count + 1
        local row = itemRows[count] or CreateItemRow(count)
        row.itemID = itemID
        row.icon:SetShown(itemID ~= nil)
        if itemID then row.icon:SetTexture(ui.Icon({ itemID = itemID })) end
        for c = 1, #ITEM_COLUMNS do row.cells[c]:SetText((select(c, ...)) or "") end
        row:Show()
    end
    local function AddSummary(label, value, source)
        AddRow(nil, "|cffffd100" .. label .. "|r", "", "", "", source and Grey(source) or "", value)
    end

    if n then
        for _, m in ipairs(n.materials) do
            local name, link = ns.ItemInfo(m.itemID)
            AddRow(m.itemID, link or name or ("item " .. m.itemID), tostring(m.count), format("%.2f", m.count / n.count),
                m.unit and ns.Money(m.unit) or ui.DASH, Grey(m.source or "no price"),
                m.unit and ns.Money(m.unit * m.count) or ui.DASH)
        end
        AddRow(nil)
        AddSummary("Cost per item", n.paid and ns.Money(n.paid) or ui.DASH, n.costSource or "no price")
        AddSummary("Materials per item", n.unpriced == 0 and ((n.market and APPROX or "") .. ns.Money(n.worth / n.count)) or ui.DASH)
        AddSummary("Profit per item", Profit(n, n.count))
        AddRow(nil)
        AddSummary("Destroyed", tostring(n.count))
        AddSummary("Cost", n.paid and ns.Money(n.cost) or ui.DASH)
        AddSummary("Materials", Worth(n))
        AddSummary("Profit (est.)", Profit(n))
    end
    for i = count + 1, #itemRows do
        itemRows[i]:Hide()
        itemRows[i].itemID = nil
    end
    itemPage.content:SetHeight(max(1, count * ui.ROW_HEIGHT))
    return not n and "Not disenchanted in this period." or nil,
        n and n.market and ns.ScannedNote() or ""
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

local function CreatePage(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    return f
end

local function CreateHeader(parent, col, headerY)
    local h = CreateFrame("Button", nil, parent)
    h:SetSize(col.width, 18)
    h:SetPoint("TOPLEFT", 14 + col.x, headerY)
    h.label = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    h.label:SetAllPoints()
    h.label:SetJustifyH(col.justify)
    h.label:SetWordWrap(false)
    h.label:SetText(col.text)
    h.text, h.sort = col.text, col.sort
    return h
end

local function CreateList(headerY)
    list = CreatePage(page)
    for _, col in ipairs(COLUMNS) do
        local h = CreateHeader(list, col, headerY)
        if col.sort then
            h:SetScript("OnClick", function()
                local s = ui.Settings()
                -- By default the item disenchanted last is on top.
                s.disenchantSort, s.disenchantDesc = ui.NextSorting(s.disenchantSort or "recent",
                    s.disenchantDesc ~= false, col.sort, col.sort ~= "item", "recent", true)
                ns.RefreshWindow()
            end)
            headerButtons[#headerButtons + 1] = h
        end
    end
    list.scroll, list.content = ui.CreateScrollList(headerY, list)
    list.totals = ui.CreateTotals(TOTAL_COLUMNS, list)
end

local function CreateItemPage(barX, barY, headerY)
    itemPage = CreatePage(page)
    local bar = CreateFrame("Frame", nil, itemPage)
    bar:SetPoint("TOPLEFT", barX, barY)
    bar:SetSize(ui.WIDTH - 12 - barX, 24)
    local back = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    back:SetSize(72, 22)
    back:SetPoint("LEFT")
    back:SetText("Back")
    back:SetScript("OnClick", function() Open(nil) end)
    itemPage.icon = bar:CreateTexture(nil, "ARTWORK")
    itemPage.icon:SetSize(22, 22)
    itemPage.icon:SetPoint("LEFT", back, "RIGHT", 12, 0)
    itemPage.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    itemPage.title:SetPoint("LEFT", itemPage.icon, "RIGHT", 6, 0)
    ui.CreateItemButton(bar, itemPage.icon, itemPage.title, function()
        if itemPage.item then return itemPage.item.itemID, itemPage.item.link end
    end)
    for _, col in ipairs(ITEM_COLUMNS) do CreateHeader(itemPage, col, headerY) end
    itemPage.scroll, itemPage.content = ui.CreateScrollList(headerY, itemPage)
end

function Tab.Create(frame, barX, barY, headerY)
    page = CreatePage(frame)
    CreateList(headerY)
    CreateItemPage(barX, barY, headerY)
    page:Hide()
end

function Tab.SetShown(shown)
    page:SetShown(shown)
end

-- Whether an item's page is open, which has no filters.
function Tab.InItem()
    return open ~= nil
end

function Tab.Reset()
    open = nil
end

function Tab.ScrollToTop()
    list.scroll:SetVerticalScroll(0)
end

-- Returns the text for an empty list (or nil) and the line at the bottom of the window.
function Tab.Refresh()
    list:SetShown(not open)
    itemPage:SetShown(open ~= nil)
    if open then return RefreshItem() end
    return RefreshList()
end
