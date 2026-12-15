-- The Crafting tab: every item with a known recipe, with its crafting cost, average sale and margin in
-- the selected period. Clicking one opens its recipe page: the ingredients, and the same totals for the
-- last 30 days. Loaded after LedgerWindow.lua, which shows the tab and shares its helpers in ns.ui.

local _, ns = ...
local ui = ns.ui

local CraftingTab = {}
ns.CraftingTab = CraftingTab

local QUESTION_NAME = "item %d"  -- until the item's name is loaded

-- x offset inside the row, width, justification, sort key (as in LedgerWindow.lua)
local COLUMNS = {
    { text = "Item", x = 0, width = 215, justify = "LEFT", sort = "item", icon = true },
    { text = "Cost", x = 220, width = 125, justify = "RIGHT", sort = "cost" },
    { text = "Avg sale", x = 350, width = 120, justify = "RIGHT", sort = "sale" },
    { text = "Margin", x = 475, width = 120, justify = "RIGHT", sort = "margin" },
    { text = "%", x = 600, width = 50, justify = "RIGHT", sort = "percent" },
    { text = "Sold", x = 655, width = 50, justify = "RIGHT", sort = "sold" },
    { text = "Sell-through", x = 710, width = 95, justify = "RIGHT", sort = "rate" },
}

-- The recipe page. The texts of Total and Last 30 days are set on refresh.
local RECIPE_COLUMNS = {
    { text = "Ingredient", x = 0, width = 215, justify = "LEFT", icon = true },
    { text = "Count", x = 220, width = 45, justify = "RIGHT" },
    { text = "Each", x = 270, width = 115, justify = "RIGHT" },
    { text = "", x = 390, width = 155, justify = "RIGHT" },
    { text = "Price from", x = 560, width = 85, justify = "LEFT" },
    { text = "", x = 645, width = 160, justify = "RIGHT" },
}

local page, list, recipePage
local headerButtons, rows, recipeHeaders, recipeRows = {}, {}, {}, {}
local open  -- item ID of the recipe page, or nil for the list

local function Sort()
    local s = ui.Settings()
    s.craftSort = s.craftSort or "margin"
    if s.craftDesc == nil then s.craftDesc = true end
    return s
end

local function NameAndLink(itemID)
    local name, link = ns.ItemInfo(itemID)
    return name or format(QUESTION_NAME, itemID), link
end

-------------------------------------------------------------------------------
-- Data
-------------------------------------------------------------------------------

-- [itemID] = group of that item's entries since then, for the items in wanted.
local function ItemGroups(since, wanted)
    local groups = {}
    for _, e in ipairs(ui.SourceEntries(ui.Settings().allChars)) do
        if (e.time or 0) >= since and not e.junk then
            local id = e.itemID or ns.ItemIDFromLink(e.link) or ns.ItemIDForName(ns.EntryName(e))
            if id and wanted[id] then
                groups[id] = groups[id] or ui.NewGroup(ns.EntryName(e) or "?", ns.EntryName(e) or "?")
                ui.AddToGroup(groups[id], e)
            end
        end
    end
    return groups
end

-- An item's numbers. Without sales or with an ingredient without a price there's no margin.
local function Numbers(g, craft)
    local n = { group = g, craft = craft, sold = g.sold }
    if craft.unknown == 0 then n.cost = craft.unit end
    if g.ahSold > 0 then n.sale = g.ahEarned / g.ahSold end
    if n.cost and n.sale then
        n.margin = n.sale - n.cost
        if n.cost > 0 then n.percent = n.margin / n.cost * 100 end
    end
    n.rate = ui.SellThrough(g.ahSold, g.cancelled, g.expired)
    return n
end

-- The craftable items as entries, for the filters.
function CraftingTab.Items()
    local items = {}
    for itemID in pairs(ns.CraftedItems()) do
        items[#items + 1] = { itemID = itemID, time = time() }
    end
    return items
end

local function BuildList(since)
    local crafted = ns.CraftedItems()
    local groups = ItemGroups(since, crafted)
    local prices = ns.PurchasePrices(since)
    local result = {}
    for itemID in pairs(crafted) do
        local craft = ui.MatchesFilter({ itemID = itemID }) and ns.CraftCost(itemID, since, prices)
        if craft then
            local name, link = NameAndLink(itemID)
            local n = Numbers(groups[itemID] or ui.NewGroup(name, name), craft)
            n.itemID, n.name, n.link, n.item = itemID, name, link, name:lower()
            result[#result + 1] = n
        end
    end
    return result
end

-- Items without a value for the column go last, whichever way it's sorted.
local function SortList(items, key, desc)
    table.sort(items, function(a, b)
        local va, vb = a[key], b[key]
        if va ~= vb then
            if va == nil then return false end
            if vb == nil then return true end
            if desc then return va > vb end
            return va < vb
        end
        if a.item ~= b.item then return a.item < b.item end
        return a.itemID < b.itemID
    end)
end

-------------------------------------------------------------------------------
-- List
-------------------------------------------------------------------------------

local function PercentText(value)
    return value and format("%d%%", floor(value + 0.5)) or ui.DASH
end

local function OpenRecipePage(itemID)
    open = itemID
    GameTooltip:Hide()
    recipePage.scroll:SetVerticalScroll(0)
    ns.RefreshWindow()
end

local function CreateRow(i)
    local row = ui.CreateRowFrame(list.content, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = ui.CreateCells(row, COLUMNS)
    row:SetScript("OnEnter", function(self)
        local n = self.item
        if not n then return end
        self.windows = ui.CraftWindows(n.group, n.itemID, ui.Settings().period)
        ui.ShowCraftTooltip(self)
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        local n = self.item
        if not n then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(n.link)
        elseif IsControlKeyDown() then
            ns.OpenCraft(n.itemID)
        else
            OpenRecipePage(n.itemID)
        end
    end)
    rows[i] = row
    return row
end

local function RefreshList()
    local s = Sort()
    local items = BuildList(ui.PeriodStart(s.period))
    SortList(items, s.craftSort, s.craftDesc)
    for _, h in ipairs(headerButtons) do
        local arrow = h.sort == s.craftSort and (s.craftDesc and " |cffffd100v|r" or " |cffffd100^|r") or ""
        h.label:SetText(h.text .. arrow)
    end
    for i, n in ipairs(items) do
        local row = rows[i] or CreateRow(i)
        local cells = row.cells
        row.item = n
        row.icon:SetTexture(ui.Icon(n))
        cells[1]:SetText(n.link or n.name)
        cells[2]:SetText(n.cost and ns.Money(n.cost) or format("|cffa0a0a0%d unknown|r", n.craft.unknown))
        cells[3]:SetText(n.sale and ns.Money(n.sale) or ui.DASH)
        cells[4]:SetText(n.margin and ui.SignedMoney(n.margin) or ui.DASH)
        cells[5]:SetText(PercentText(n.percent))
        cells[6]:SetText(ui.CountText(n.sold))
        cells[7]:SetText(PercentText(n.rate))
        row:Show()
    end
    for i = #items + 1, #rows do
        rows[i]:Hide()
        rows[i].item = nil
    end
    list.content:SetHeight(max(1, #items * ui.ROW_HEIGHT))

    local empty
    if #items == 0 then
        empty = next(ns.CraftedItems()) and "Nothing matches the filter."
            or "No recipes yet. They're added when you open a profession window."
    end
    return empty, format("%d craftable items", #items)
end

-------------------------------------------------------------------------------
-- Recipe page
-------------------------------------------------------------------------------

local function CreateRecipeRow(i)
    local row = ui.CreateRowFrame(recipePage.content, i)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ui.ICON_SIZE, ui.ICON_SIZE)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = ui.CreateCells(row, RECIPE_COLUMNS)
    row:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetItemByID(self.itemID)
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", GameTooltip_Hide)
    row:SetScript("OnClick", function(self)
        if not self.itemID then return end
        if IsModifiedClick("CHATLINK") then
            ui.LinkInChat(select(2, ns.ItemInfo(self.itemID)))
        elseif IsControlKeyDown() then
            ns.OpenCraft(self.itemID)
        end
    end)
    recipeRows[i] = row
    return row
end

local function PriceSource(part)
    if not part.unit then return "|cffa0a0a0no price|r" end
    return "|cffa0a0a0" .. (part.crafted and "crafted" or part.vendor and "vendor" or part.older and "older price"
        or "bought") .. "|r"
end

local function PartTotal(part)
    return part and part.unit and ns.Money(part.unit * part.count) or ui.DASH
end

local function RefreshRecipe()
    local period = ui.Settings().period
    local since, since30 = ui.PeriodStart(period), time() - ui.CRAFT_DAYS * 86400
    local craft = ns.CraftCost(open, since)
    if not craft then  -- the recipe is gone
        open = nil
        ns.RefreshWindow()
        return
    end
    local craft30 = ns.CraftCost(open, since30, nil, craft.recipeID)
    local name, link = NameAndLink(open)
    local wanted = { [open] = true }
    local now = Numbers(ItemGroups(since, wanted)[open] or ui.NewGroup(name, name), craft)
    local last = Numbers(ItemGroups(since30, wanted)[open] or ui.NewGroup(name, name), craft30)

    recipePage.icon:SetTexture(ui.Icon({ itemID = open }))
    recipePage.title:SetText(link or name)
    recipeHeaders[4]:SetText(ui.PeriodLabel(period))
    recipeHeaders[6]:SetText(format("Last %d days", ui.CRAFT_DAYS))

    local count = 0
    local function AddRow(itemID, ...)
        count = count + 1
        local row = recipeRows[count] or CreateRecipeRow(count)
        row.itemID = itemID
        row.icon:SetShown(itemID ~= nil)
        if itemID then row.icon:SetTexture(ui.Icon({ itemID = itemID })) end
        for c = 1, #RECIPE_COLUMNS do row.cells[c]:SetText((select(c, ...)) or "") end
        row:Show()
    end
    local function AddSummary(label, value, value30)
        AddRow(nil, "|cffffd100" .. label .. "|r", "", "", value, "", value30)
    end

    for i, part in ipairs(craft.parts) do
        local partName, partLink = NameAndLink(part.itemID)
        AddRow(part.itemID, partLink or partName, tostring(part.count), part.unit and ns.Money(part.unit) or ui.DASH,
            PartTotal(part), PriceSource(part), PartTotal(craft30.parts[i]))
    end
    AddRow(nil)
    local function Sale(n) return n.sale and ns.Money(n.sale) or ui.DASH end
    local function Margin(n) return n.margin and ui.SignedMoney(n.margin) or ui.DASH end
    AddSummary("One craft", ui.CostText(craft.total, craft), ui.CostText(craft30.total, craft30))
    if craft.max > 1 then
        local makes = craft.min == craft.max and tostring(craft.min) or (craft.min .. "-" .. craft.max)
        AddSummary("Makes", makes, makes)
        AddSummary("Cost each", ui.CostText(craft.unit, craft), ui.CostText(craft30.unit, craft30))
    end
    AddSummary("Avg sale, after the cut", Sale(now), Sale(last))
    AddSummary("Margin each", Margin(now), Margin(last))
    AddSummary("Margin %", PercentText(now.percent), PercentText(last.percent))

    for i = count + 1, #recipeRows do
        recipeRows[i]:Hide()
        recipeRows[i].itemID = nil
    end
    recipePage.content:SetHeight(count * ui.ROW_HEIGHT)
    return nil, ui.StatsText(now.group, true)
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

local function CreatePage(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    return f
end

local function CreateList(headerY)
    list = CreatePage(page)
    for _, col in ipairs(COLUMNS) do
        local h = CreateFrame("Button", nil, list)
        h:SetSize(col.width, 18)
        h:SetPoint("TOPLEFT", 14 + col.x, headerY)
        h.label = h:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        h.label:SetAllPoints()
        h.label:SetJustifyH(col.justify)
        h.label:SetWordWrap(false)
        h.text, h.sort = col.text, col.sort
        h:SetScript("OnClick", function()
            local s = Sort()
            if s.craftSort == col.sort then
                s.craftDesc = not s.craftDesc
            else
                s.craftSort = col.sort
                s.craftDesc = col.sort ~= "item"
            end
            ns.RefreshWindow()
        end)
        headerButtons[#headerButtons + 1] = h
    end
    list.scroll, list.content = ui.CreateScrollList(headerY, list)
end

local function CreateRecipePage(barY, headerY)
    recipePage = CreatePage(page)
    local bar = CreateFrame("Frame", nil, recipePage)
    bar:SetPoint("TOPLEFT", 12, barY)
    bar:SetSize(ui.WIDTH - 24, 24)

    local back = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    back:SetSize(72, 22)
    back:SetPoint("LEFT")
    back:SetText("Back")
    back:SetScript("OnClick", function()
        open = nil
        GameTooltip:Hide()
        ns.RefreshWindow()
    end)
    recipePage.icon = bar:CreateTexture(nil, "ARTWORK")
    recipePage.icon:SetSize(22, 22)
    recipePage.icon:SetPoint("LEFT", back, "RIGHT", 12, 0)
    recipePage.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    recipePage.title:SetPoint("LEFT", recipePage.icon, "RIGHT", 6, 0)
    ui.CreateItemButton(bar, recipePage.icon, recipePage.title, function()
        return open, open and select(2, ns.ItemInfo(open))
    end)

    local craftButton = CreateFrame("Button", nil, bar, "UIPanelButtonTemplate")
    craftButton:SetSize(130, 22)
    craftButton:SetPoint("RIGHT", -8, 0)
    craftButton:SetText("Open profession")
    craftButton:SetScript("OnClick", function() ns.OpenCraft(open) end)

    for c, col in ipairs(RECIPE_COLUMNS) do
        local label = recipePage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        label:SetPoint("TOPLEFT", 12 + col.x, headerY - 2)
        label:SetWidth(col.width)
        label:SetJustifyH(col.justify)
        label:SetWordWrap(false)
        label:SetText(col.text)
        recipeHeaders[c] = label
    end
    recipePage.scroll, recipePage.content = ui.CreateScrollList(headerY, recipePage)
end

function CraftingTab.Create(frame, barY, headerY)
    page = CreatePage(frame)
    CreateList(headerY)
    CreateRecipePage(barY, headerY)
    page:Hide()
end

function CraftingTab.SetShown(shown)
    page:SetShown(shown)
end

-- Whether a recipe page is open, which has no filters.
function CraftingTab.InRecipe()
    return open ~= nil
end

function CraftingTab.Reset()
    open = nil
end

function CraftingTab.ScrollToTop()
    list.scroll:SetVerticalScroll(0)
end

-- Returns the text for an empty list (or nil) and the line at the bottom of the window.
function CraftingTab.Refresh()
    list:SetShown(not open)
    recipePage:SetShown(open ~= nil)
    if open then return RefreshRecipe() end
    return RefreshList()
end
