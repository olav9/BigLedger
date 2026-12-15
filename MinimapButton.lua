-- The minimap icon: click opens the window, drag moves it, right-click has a menu to hide it.
-- /ledger minimap hides or shows it. Settings are account-wide, in LedgerDB.minimap.

local _, ns = ...

local ICON = "Interface\\Icons\\INV_Misc_Book_10"  -- keep in sync with IconTexture in the TOC
local DEFAULT_ANGLE = 200  -- degrees: 0 is right, counterclockwise

local button

local function Settings()
    LedgerDB.minimap = LedgerDB.minimap or {}
    return LedgerDB.minimap
end

local function UpdatePosition()
    local angle = math.rad(Settings().angle or DEFAULT_ANGLE)
    local radius = Minimap:GetWidth() / 2 + 5
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

-- Only runs while the icon is being dragged.
local function OnDragUpdate()
    local centerX, centerY = Minimap:GetCenter()
    local cursorX, cursorY = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    Settings().angle = math.deg(math.atan2(cursorY / scale - centerY, cursorX / scale - centerX))
    UpdatePosition()
end

local function StopDrag(self)
    self:SetScript("OnUpdate", nil)
end

local function ShowMenu(self)
    if not (MenuUtil and MenuUtil.CreateContextMenu) then return end
    GameTooltip:Hide()
    MenuUtil.CreateContextMenu(self, function(_, root)
        root:CreateTitle("Ledger")
        root:CreateButton("Hide minimap icon", ns.ToggleMinimapButton)
    end)
end

local function CreateButton()
    button = CreateFrame("Button", "LedgerMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("AnyUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    -- Same layering as the game's own minimap buttons: dark disc, icon, gold ring.
    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetPoint("TOPLEFT", 7, -5)

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(17, 17)
    icon:SetTexture(ICON)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    icon:SetPoint("TOPLEFT", 7, -6)

    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetPoint("TOPLEFT")

    button:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            ShowMenu(self)
        else
            ns.ToggleWindow()
        end
    end)
    button:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    button:SetScript("OnDragStop", StopDrag)
    button:SetScript("OnHide", StopDrag)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("Ledger")
        GameTooltip:AddLine("Click to open", 1, 1, 1)
        GameTooltip:AddLine("Right-click for options", 1, 1, 1)
        GameTooltip:AddLine("Drag to move", 0.7, 0.7, 0.7)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", GameTooltip_Hide)
end

-- Creates the icon the first time it's needed, so a hidden one costs nothing. Called at login,
-- once LedgerDB is loaded.
function ns.UpdateMinimapButton()
    local shown = not Settings().hidden
    if shown and not button then CreateButton() end
    if not button then return end
    if shown then UpdatePosition() end
    button:SetShown(shown)
end

function ns.IsMinimapButtonShown()
    return not Settings().hidden
end

function ns.SetMinimapButtonShown(shown)
    Settings().hidden = not shown
    ns.UpdateMinimapButton()
end

-- From the icon's menu or /ledger minimap; the window's options tab has a checkbox for it too.
function ns.ToggleMinimapButton()
    local shown = not ns.IsMinimapButtonShown()
    ns.SetMinimapButtonShown(shown)
    ns.RefreshWindow()
    ns.Print(shown and "minimap icon shown." or "minimap icon hidden. /ledger minimap shows it again.")
end
