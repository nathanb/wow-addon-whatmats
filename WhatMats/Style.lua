local ADDON, ns = ...

local GOLD = CreateColor(0.80, 0.62, 0.28, 1)
local GOLD_CLEAR = CreateColor(0.80, 0.62, 0.28, 0)
local GOLD_BRIGHT = CreateColor(1, 0.78, 0.37, 1)
local GOLD_BRIGHT_CLEAR = CreateColor(1, 0.78, 0.37, 0)
local GOLD_DIM = CreateColor(0.50, 0.38, 0.19, 1)
local BUTTON_EDGE = CreateColor(0.61, 0.44, 0.18, 1)
local GOLD_MUTED = CreateColor(0.38, 0.32, 0.22, 1)
local WINDOW_FILL = CreateColor(0.065, 0.058, 0.048, 0.95)
local PANEL_FILL = CreateColor(0, 0, 0, 0.35)
local WHITE = CreateColor(1, 1, 1, 1)
local BUTTON_BOTTOM = CreateColor(0.07, 0.08, 0.10, 1)
local BUTTON_TOP = CreateColor(0.13, 0.15, 0.18, 1)
local SELECTED_BOTTOM = CreateColor(0.24, 0.17, 0.06, 1)
local SELECTED_TOP = CreateColor(0.42, 0.30, 0.11, 1)

local CORNER_GLOW = 40

ns.STYLE = { dim = GOLD_DIM, muted = GOLD_MUTED, window = WINDOW_FILL, panel = PANEL_FILL }

-- One physical pixel depends on the UI scale, so lines are resized when it changes.
local lines = {}

local function SizeLine(line)
  if line.vertical then
    PixelUtil.SetWidth(line.texture, 1, 1)
  else
    PixelUtil.SetHeight(line.texture, 1, 1)
  end
end

local function Line(parent, vertical, color, sublevel)
  local texture = parent:CreateTexture(nil, "BORDER", nil, sublevel)
  texture:SetColorTexture(color:GetRGBA())
  local line = { texture = texture, vertical = vertical }
  table.insert(lines, line)
  SizeLine(line)
  return texture
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("UI_SCALE_CHANGED")
events:RegisterEvent("DISPLAY_SIZE_CHANGED")
events:SetScript("OnEvent", function()
  for _, line in ipairs(lines) do SizeLine(line) end
end)

function ns.Skin(frame, fill, edge)
  frame.fill = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
  frame.fill:SetAllPoints()
  frame.fill:SetColorTexture(fill:GetRGBA())
  for _, side in ipairs({ "TOP", "BOTTOM" }) do
    local line = Line(frame, false, edge)
    line:SetPoint(side .. "LEFT")
    line:SetPoint(side .. "RIGHT")
  end
  for _, side in ipairs({ "LEFT", "RIGHT" }) do
    local line = Line(frame, true, edge)
    line:SetPoint("TOP" .. side)
    line:SetPoint("BOTTOM" .. side)
  end
end

-- Brightens the border at each corner, fading out along both edges.
function ns.CornerGlow(frame)
  for _, v in ipairs({ "TOP", "BOTTOM" }) do
    for _, h in ipairs({ "LEFT", "RIGHT" }) do
      local across = Line(frame, false, WHITE, 1)
      across:SetPoint(v .. h)
      across:SetWidth(CORNER_GLOW)
      across:SetGradient("HORIZONTAL", h == "LEFT" and GOLD_BRIGHT or GOLD_BRIGHT_CLEAR, h == "LEFT" and GOLD_BRIGHT_CLEAR or GOLD_BRIGHT)
      local down = Line(frame, true, WHITE, 1)
      down:SetPoint(v .. h)
      down:SetHeight(CORNER_GLOW)
      down:SetGradient("VERTICAL", v == "BOTTOM" and GOLD_BRIGHT or GOLD_BRIGHT_CLEAR, v == "BOTTOM" and GOLD_BRIGHT_CLEAR or GOLD_BRIGHT)
    end
  end
end

-- fade: bright gold running out to the right, instead of a flat dim line.
function ns.Divider(parent, fade)
  local line = Line(parent, false, fade and WHITE or GOLD_DIM)
  if fade then line:SetGradient("HORIZONTAL", GOLD, GOLD_CLEAR) end
  return line
end

local function SetSelected(button, selected)
  button.fill:SetGradient("VERTICAL", selected and SELECTED_BOTTOM or BUTTON_BOTTOM, selected and SELECTED_TOP or BUTTON_TOP)
end

function ns.FlatButton(parent, text)
  local button = CreateFrame("Button", nil, parent)
  ns.Skin(button, WHITE, BUTTON_EDGE)
  button.SetSelected = SetSelected
  button:SetSelected(false)
  local hover = button:CreateTexture(nil, "HIGHLIGHT")
  hover:SetAllPoints()
  hover:SetColorTexture(1, 1, 1, 0.12)
  local pushed = button:CreateTexture(nil, "ARTWORK")
  pushed:SetAllPoints()
  pushed:SetColorTexture(0, 0, 0, 0.3)
  button:SetPushedTexture(pushed)
  button:SetPushedTextOffset(1, -1)
  button:SetNormalFontObject("GameFontHighlightSmall")
  if text then button:SetText(text) end
  return button
end

function ns.FitButton(button)
  button:SetWidth(button:GetFontString():GetStringWidth() + 14)
end

function ns.CloseButton(parent)
  local button = ns.FlatButton(parent)
  button:SetSize(18, 18)
  for _, dir in ipairs({ 1, -1 }) do
    local stroke = button:CreateLine(nil, "OVERLAY")
    stroke:SetColorTexture(GOLD:GetRGBA())
    stroke:SetThickness(1.5)
    stroke:SetStartPoint("CENTER", button, -4, -4 * dir)
    stroke:SetEndPoint("CENTER", button, 4, 4 * dir)
  end
  button:SetScript("OnClick", function() parent:Hide() end)
  return button
end

-- Plus/minus box for collapsible rows.
function ns.ToggleBox(parent)
  local button = ns.FlatButton(parent)
  button:SetSize(14, 14)
  local across = button:CreateTexture(nil, "OVERLAY")
  across:SetColorTexture(GOLD:GetRGBA())
  across:SetSize(8, 2)
  across:SetPoint("CENTER")
  local down = button:CreateTexture(nil, "OVERLAY")
  down:SetColorTexture(GOLD:GetRGBA())
  down:SetSize(2, 8)
  down:SetPoint("CENTER")
  function button:SetOpen(open) down:SetShown(not open) end
  return button
end

function ns.StepButton(parent, dir)
  local button = ns.FlatButton(parent)
  button:SetSize(18, 18)
  local arrow = button:CreateTexture(nil, "OVERLAY")
  arrow:SetAtlas(dir < 0 and "common-dropdown-icon-back" or "common-dropdown-icon-next", true)
  arrow:SetScale(0.8)
  arrow:SetPoint("CENTER")
  return button
end

function ns.FlatCheck(parent)
  local check = CreateFrame("CheckButton", nil, parent, "MinimalCheckboxArtTemplate")
  check:SetSize(20, 20)
  -- The template draws its art at atlas size, larger than our rows.
  for _, key in ipairs({ "NormalTexture", "PushedTexture", "HighlightTexture", "CheckedTexture", "DisabledCheckedTexture" }) do
    check[key]:ClearAllPoints()
    check[key]:SetAllPoints(check)
  end
  return check
end
