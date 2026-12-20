-- Wukong Orion, Fluent layout: one window, logical controls, bounded tab cache.
-- Flat cards on an inset panel, a sidebar with one accent indicator; only the floating toggle animates continuously.
-- Colors follow wukonghud.com presets. This module fetches no remote code (only an optional background picture).
local Input = game:GetService("UserInputService")
local Http = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Environment = type(getgenv) == "function" and getgenv() or _G
local Language = Environment.WK_ORION_LANG or {}

local TOP_BAR, PAGE_HEADER, ROW, ROW_DESC, TOGGLE_SIZE = 44, 54, 38, 52, 60

local Black = Color3.new()
local Gold = Color3.fromRGB(245, 200, 90)

-- Colors that follow the accent; shared by the presets and a custom accent.
local function DeriveAccent(theme)
	theme.Shadow = theme.Accent:Lerp(Black, 0.45)
	theme.OnAccent = theme.Accent:Lerp(Black, 0.83)
	theme.Selected = theme.Main:Lerp(theme.Accent, 0.22)
	-- The Premium chip stays gold in every theme so the tier reads at a glance.
	theme.Gold, theme.GoldBack = Gold, theme.Main:Lerp(Gold, 0.16)
	return theme
end

-- Three surface steps from one hue: frame (Rail) < content panel (Main) < cards (Second).
-- Every preset keeps the same steps, so the layout reads the same in any color.
-- depth < 1 pushes every surface toward black (the black-and-color presets).
local function BuildTheme(accent, hue, saturation, depth)
	depth = depth or 1
	local function tone(scale, value) return Color3.fromHSV(hue, saturation * scale, value * depth) end
	return DeriveAccent({
		Rail = tone(1, 0.055), Main = tone(1, 0.12), Second = tone(0.9, 0.18),
		Divider = tone(0.85, 0.22), Stroke = tone(0.8, 0.27), Track = tone(0.7, 0.32),
		Text = Color3.fromRGB(247, 244, 236), TextDark = Color3.fromHSV(hue, 0.07, 0.74),
		Accent = accent
	})
end

-- Default: orange-gold on near-black (warm undertone). The old jade default is kept as "Jade".
local Palette = BuildTheme(Color3.fromRGB(255, 170, 45), 0.085, 0.18, 0.82)
-- One dark and at most one colored preset per hue, so no two entries look alike.
local ThemeOrder = {"Default", "Jade", "BlackRed", "Graphite", "Ocean", "Emerald", "Violet", "Sakura", "Crimson"}
local OrionLib = {
	Version = "7.0.0",
	Build = "wk-20261220-fluent-b9",
	Themes = {
		-- Dark presets: black body, the color lives in the accent.
		Default = Palette,
		Jade = BuildTheme(Color3.fromRGB(84, 170, 137), 0.75, 0.24),
		BlackRed = BuildTheme(Color3.fromRGB(232, 52, 66), 0.99, 0.3, 0.78),
		Graphite = BuildTheme(Color3.fromRGB(225, 225, 230), 0.66, 0.05),
		-- Colored presets: the whole body carries the hue (depth ~1.8 lifts every surface), the accent is a
		-- lighter tint of the same hue so toggles and sliders still read on the colored cards.
		Ocean = BuildTheme(Color3.fromRGB(110, 195, 255), 0.6, 0.72, 1.9),
		Emerald = BuildTheme(Color3.fromRGB(110, 230, 160), 0.4, 0.65, 1.75),
		Violet = BuildTheme(Color3.fromRGB(200, 170, 255), 0.75, 0.6, 1.9),
		Sakura = BuildTheme(Color3.fromRGB(255, 170, 210), 0.93, 0.5, 1.9),
		Crimson = BuildTheme(Color3.fromRGB(255, 150, 160), 0.99, 0.75, 1.9)
	},
	SelectedTheme = "Default",
	Connections = {}, Flags = {}, Elements = {},
	-- Strong keys: Roblox drops the Lua handle of an Instance no script holds, which would silently
	-- remove it from a weak table and leave it in the old colors after a theme change.
	ThemeObjects = {},
	MotionConfig = {Reduced = true, Speed = 1}, Destroyed = false,
	Folder = "OrionLib", SaveCfg = false
}
local Theme = Palette
-- Card rows follow the menu transparency; weak keys so unmounted rows drop out.
local Surfaces, SurfaceGlass = setmetatable({}, {__mode = "k"}), 0
local Windows, Icons = {}, {}
local WindowMethods, TabMethods, ControlMethods = {}, {}, {}
WindowMethods.__index = WindowMethods
TabMethods.__index = TabMethods
ControlMethods.__index = ControlMethods
local BuildControl, MountTab, UnmountTab, SelectTab, SearchWindow, LayoutWindow
local ApplyPreferences, SavePreferences, SaveFlags
local ActivePointer

local function Copy(value, seen)
	if type(value) ~= "table" then return value end
	seen = seen or {}
	if seen[value] then return seen[value] end
	local result = {}
	seen[value] = result
	for key, item in pairs(value) do result[key] = Copy(item, seen) end
	return result
end

local function Color(value, fallback)
	if typeof(value) == "Color3" then return value end
	if type(value) == "table" then
		local r, g, b = tonumber(value.R or value.r), tonumber(value.G or value.g), tonumber(value.B or value.b)
		if r and g and b then
			local unit = math.max(r, g, b) <= 1 and 1 or 255
			return Color3.new(math.clamp(r / unit, 0, 1), math.clamp(g / unit, 0, 1), math.clamp(b / unit, 0, 1))
		end
	end
	return fallback
end

local function Merge(target, source)
	if type(source) ~= "table" then return target end
	for key, current in pairs(target) do
		local value = source[key]
		if value ~= nil then
			if typeof(current) == "Color3" then target[key] = Color(value, current)
			elseif type(current) == "table" then Merge(current, value)
			elseif type(current) == type(value) then target[key] = value end
		end
	end
	return target
end

local function Encode(value)
	if typeof(value) == "Color3" then return {__type = "Color3", R = value.R, G = value.G, B = value.B} end
	if type(value) ~= "table" then return value end
	local result = {}
	for key, item in pairs(value) do result[key] = Encode(item) end
	return result
end

local function Decode(value)
	if type(value) ~= "table" then return value end
	if value.__type == "Color3" then return Color(value, Palette.Accent) end
	local result = {}
	for key, item in pairs(value) do result[key] = Decode(item) end
	return result
end

local function ReadJson(path)
	if type(readfile) ~= "function" then return nil end
	local ok, value = pcall(function() return Decode(Http:JSONDecode(readfile(path))) end)
	return ok and type(value) == "table" and value or nil
end

local function WriteJson(folder, path, value)
	if type(writefile) ~= "function" then return false end
	if type(makefolder) == "function" then pcall(makefolder, folder) end
	return pcall(function() writefile(path, Http:JSONEncode(Encode(value))) end)
end

-- Shortens text on a UTF-8 boundary so Vietnamese and emoji never break mid-character.
local function Clip(text, limit)
	local length = utf8.len(text)
	if not length or length <= limit then return text end
	return string.sub(text, 1, utf8.offset(text, limit) - 1) .. "…"
end

local function New(class, parent, props)
	local object = Instance.new(class)
	if object:IsA("GuiObject") then object.BorderSizePixel = 0 end
	for key, value in pairs(props or {}) do object[key] = value end
	object.Parent = parent
	return object
end

-- Destroyed objects lose their Parent; drop them so the theme table only holds live UI.
local function PruneThemeObjects()
	local objects = OrionLib.ThemeObjects
	for object in pairs(objects) do
		if not object.Parent then objects[object] = nil end
	end
end

local PaintedSincePrune = 0
local function Paint(object, property, key)
	local objects = OrionLib.ThemeObjects
	local bindings = objects[object]
	if not bindings then
		PaintedSincePrune += 1
		if PaintedSincePrune >= 4000 then
			PaintedSincePrune = 0
			PruneThemeObjects()
		end
		bindings = {}
		objects[object] = bindings
	end
	bindings[property] = key
	object[property] = Theme[key]
	return object
end

local function Round(object, radius)
	New("UICorner", object, {CornerRadius = UDim.new(0, radius or 8)})
	return object
end

local function Stroke(object, key)
	return Paint(New("UIStroke", object, {Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}), "Color", key or "Stroke")
end

local function Frame(parent, name, size, position, key, radius)
	local object = New("Frame", parent, {Name = name, Size = size, Position = position or UDim2.new()})
	if key then Paint(object, "BackgroundColor3", key) else object.BackgroundTransparency = 1 end
	if radius then Round(object, radius) end
	return object
end

local function Text(parent, name, text, size, position, fontSize, key, bold)
	local object = New("TextLabel", parent, {
		Name = name, Text = tostring(text or ""), Size = size, Position = position or UDim2.new(),
		BackgroundTransparency = 1, TextSize = fontSize or 14, RichText = true,
		Font = bold and Enum.Font.GothamBold or Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd
	})
	return Paint(object, "TextColor3", key or "Text")
end

local function Button(parent, name, text, size, position, key)
	local object = New("TextButton", parent, {
		Name = name, Text = text or "", Size = size, Position = position or UDim2.new(),
		AutoButtonColor = false, Font = Enum.Font.GothamBold, TextSize = 14
	})
	Paint(object, "TextColor3", "Text")
	if key then Paint(object, "BackgroundColor3", key) else object.BackgroundTransparency = 1 end
	return object
end

local function List(parent, gap, padding)
	New("UIListLayout", parent, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, gap or 8)})
	if padding then
		New("UIPadding", parent, {
			PaddingTop = UDim.new(0, padding), PaddingBottom = UDim.new(0, padding),
			PaddingLeft = UDim.new(0, padding), PaddingRight = UDim.new(0, padding)
		})
	end
end

local function Scroll(parent, name, size, position, padding, gap)
	local object = New("ScrollingFrame", parent, {
		Name = name, Size = size, Position = position or UDim2.new(), BackgroundTransparency = 1,
		CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollBarThickness = 3, ScrollingDirection = Enum.ScrollingDirection.Y,
		ElasticBehavior = Enum.ElasticBehavior.WhenScrollable, ClipsDescendants = true
	})
	Paint(object, "ScrollBarImageColor3", "Track")
	List(object, gap or 8, padding)
	return object
end

-- One short tween per user action; nothing animates while idle. Reduced motion snaps instead.
local function Motion(object, goal, duration)
	if OrionLib.MotionConfig.Reduced then
		for property, value in pairs(goal) do object[property] = value end
		return
	end
	TweenService:Create(object, TweenInfo.new(duration or 0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), goal):Play()
end

local function Pad(object, top, right, bottom, left)
	return New("UIPadding", object, {
		PaddingTop = UDim.new(0, top), PaddingRight = UDim.new(0, right),
		PaddingBottom = UDim.new(0, bottom), PaddingLeft = UDim.new(0, left)
	})
end

local function RootParent()
	for _, resolver in ipairs({Environment.WK_GetUiRoot or false, gethui or get_hidden_ui or hiddenUI or false}) do
		if type(resolver) == "function" then
			local ok, result = pcall(resolver)
			if ok and typeof(result) == "Instance" then return result end
		end
	end
	return game:GetService("CoreGui")
end

local Orion = New("ScreenGui", RootParent(), {
	Name = "Orion", ResetOnSpawn = false, IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1000000
})

function OrionLib:IsRunning()
	return not self.Destroyed and Orion.Parent ~= nil
end

function OrionLib:GetRootGui()
	return Orion
end

local function Connect(owner, signal, callback)
	local connection = signal:Connect(callback)
	table.insert(OrionLib.Connections, connection)
	if owner then
		owner.Connections = owner.Connections or {}
		table.insert(owner.Connections, connection)
	end
	return connection
end

local function Disconnect(owner)
	for _, connection in ipairs(owner.Connections or {}) do connection:Disconnect() end
	table.clear(owner.Connections or {})
	for i = #OrionLib.Connections, 1, -1 do
		if not OrionLib.Connections[i].Connected then table.remove(OrionLib.Connections, i) end
	end
end

-- Hover tint for mouse users only; touch never fires a reliable MouseLeave.
local function Hover(owner, object, callback)
	if not Input.MouseEnabled then return end
	Connect(owner, object.MouseEnter, function() callback(true) end)
	Connect(owner, object.MouseLeave, function() callback(false) end)
end

local function IsPointer(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

-- One input router serves all sliders, color pickers and drag handles.
local function Pointer(owner, object, begin, move, finish)
	local function stop()
		local pointer = ActivePointer
		if not pointer or pointer.Object ~= object then return end
		ActivePointer = nil
		if pointer.EndConnection then pointer.EndConnection:Disconnect() end
		if finish then finish(pointer) end
	end
	Connect(owner, object.InputBegan, function(input)
		if not IsPointer(input) or ActivePointer then return end
		local pointer = {Owner = owner, Object = object, Input = input, Origin = input.Position, Move = move, Stop = stop}
		ActivePointer = pointer
		if begin then begin(pointer, input.Position) end
		pointer.EndConnection = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then stop() end
		end)
	end)
	Connect(owner, object.InputChanged, function(input)
		if ActivePointer and ActivePointer.Object == object then ActivePointer.DragInput = input end
	end)
end

Connect(nil, Input.InputChanged, function(input)
	local pointer = ActivePointer
	if not pointer then return end
	local mouse = pointer.Input.UserInputType == Enum.UserInputType.MouseButton1
	if input == pointer.Input or input == pointer.DragInput or (mouse and input.UserInputType == Enum.UserInputType.MouseMovement) then
		pointer.Move(pointer, input.Position)
	end
end)
Connect(nil, Input.InputEnded, function(input)
	if ActivePointer and (input == ActivePointer.Input or input.UserInputType == Enum.UserInputType.MouseButton1) then ActivePointer.Stop() end
end)

local function SearchText(...)
	local parts, seen = {}, {}
	local function collect(value)
		if type(value) == "table" then
			if seen[value] then return end
			seen[value] = true
			for _, item in pairs(value) do collect(item) end
		elseif value ~= nil and type(value) ~= "function" then
			table.insert(parts, string.lower(tostring(value):gsub("<[^>]+>", "")))
		end
	end
	for i = 1, select("#", ...) do collect(select(i, ...)) end
	return table.concat(parts, " ")
end

local function Help(raw, title, kind)
	if raw == nil or raw == false then return nil end
	local value = type(raw) == "table" and raw or {Content = raw ~= true and tostring(raw) or nil}
	return {
		Title = tostring(value.Title or value.Name or title or "Guide"),
		Content = tostring(value.Content or value.Text or value.Description or value.Desc or value.Body or Language.Help_DefaultGeneric or "View guidance for this feature."),
		Steps = type(value.Steps) == "table" and Copy(value.Steps) or (value.Steps and {tostring(value.Steps)} or {}),
		Warning = tostring(value.Warning or value.Note or value.Caution or ""),
		Keywords = Copy(value.Keywords or {}), Complex = value.Complex == true, ControlType = kind
	}
end

local function QueueSearch(window)
	window.SearchRevision += 1
	local revision = window.SearchRevision
	task.delay(0.06, function()
		if OrionLib:IsRunning() and window.SearchRevision == revision then SearchWindow(window) end
	end)
end

local function Changed(control)
	control.SearchDirty = true
	if control.Render then control.Render() end
	if control.Window.Query ~= "" then QueueSearch(control.Window) end
end

local function Fire(control, ...)
	if not OrionLib:IsRunning() then return end
	control.Initialized = true
	if control.Save and OrionLib.SaveCfg then SaveFlags() end
	if type(control.Config.Callback) == "function" then
		local ok, err = pcall(control.Config.Callback, ...)
		if not ok then warn("Wukong UI callback (" .. control.Name .. "): " .. tostring(err)) end
	end
end

-- Page subtitle: "N functions · M on" for the open tab.
local FunctionKinds = {toggle = true, button = true, slider = true, dropdown = true, textbox = true, colorpicker = true}
local function PaintSummary(window)
	local tab = window.ActiveTab
	if not tab or not window.PageSub then return end
	local total = 0
	for _, control in ipairs(tab.Controls) do if FunctionKinds[control.Kind] then total += 1 end end
	window.PageSub.Text = string.format(Language.Page_Summary or "%d functions · %d on", total, tab.OnCount or 0)
end

-- Sidebar badge: how many toggles are on in a tab. Created on first use, repainted once per frame burst.
local function PaintBadge(tab)
	if not OrionLib:IsRunning() or not tab.Button or not tab.Button.Parent then return end
	local count = tab.OnCount or 0
	if count > 0 and not tab.Badge then
		local badge = Round(New("TextLabel", tab.Button, {
			Name = "Badge", AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(18, 18),
			AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0),
			Font = Enum.Font.GothamBold, TextSize = 11, RichText = false
		}), 9)
		Paint(badge, "BackgroundColor3", "Accent")
		Paint(badge, "TextColor3", "OnAccent")
		New("UIPadding", badge, {PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 5)})
		tab.Badge = badge
	end
	if tab.Badge then
		tab.Badge.Visible, tab.Badge.Text = count > 0, tostring(count)
		tab.Title.Size = UDim2.new(1, -tab.Left - (count > 0 and 34 or 6), 1, 0)
	end
	if tab.Window.ActiveTab == tab then PaintSummary(tab.Window) end
end

local function CountOn(tab, delta)
	tab.OnCount = math.max(0, (tab.OnCount or 0) + delta)
	if tab.BadgeQueued then return end
	tab.BadgeQueued = true
	task.defer(function()
		tab.BadgeQueued = false
		PaintBadge(tab)
	end)
end

function ControlMethods:Set(value, silent)
	local kind, valid = self.Kind, true
	if kind == "label" or kind == "button" or kind == "section" then
		self.Name, self.Text = tostring(value or ""), tostring(value or "")
	elseif kind == "paragraph" then self.Content = tostring(value or "")
	elseif kind == "toggle" then
		local was = self.Value == true
		self.Value = value == true
		if was ~= self.Value then CountOn(self.Tab, self.Value and 1 or -1) end
	elseif kind == "slider" then
		local number = tonumber(value) or self.Value or self.Min
		self.Value = math.clamp(math.floor(number / self.Increment + 0.5) * self.Increment, self.Min, self.Max)
	elseif kind == "dropdown" then
		if self.Multi then
			local requested, chosen = type(value) == "table" and value or {value}, {}
			for _, option in ipairs(self.Options) do
				if table.find(requested, option) and not table.find(chosen, option) then table.insert(chosen, option) end
			end
			self.Value = chosen
		else
			valid = table.find(self.Options, value) ~= nil
			self.Value = valid and value or "..."
		end
	elseif kind == "textbox" then self.Value = tostring(value or "")
	elseif kind == "colorpicker" then
		local resolved = Color(value)
		valid = resolved ~= nil
		if resolved then self.Value = resolved end
	end
	Changed(self)
	if kind == "dropdown" and self.RebuildOptions then self.RebuildOptions() end
	if valid and not silent and kind ~= "textbox" and kind ~= "label" and kind ~= "paragraph" and kind ~= "section" and kind ~= "button" then
		Fire(self, Copy(self.Value))
	end
	return valid
end

function ControlMethods:SetSilent(value)
	return self:Set(value, true)
end

function ControlMethods:SetName(name)
	self.Name, self.Text = tostring(name or ""), tostring(name or "")
	Changed(self)
	return self
end

function ControlMethods:SetStatus(data)
	self.Content, self.Fields, self.Note = tostring(data.Content or ""), Copy(data.Fields or {}), tostring(data.Note or "")
	Changed(self)
	return self
end
ControlMethods.SetDesc = ControlMethods.Set
ControlMethods.SetContent = ControlMethods.Set
ControlMethods.Update = ControlMethods.Set

function ControlMethods:Refresh(options, delete)
	if self.Kind ~= "dropdown" then return self:Set(options) end
	if delete ~= false then self.Options = {} end
	for _, option in ipairs(type(options) == "table" and options or {}) do
		if not table.find(self.Options, option) then table.insert(self.Options, option) end
	end
	self:SetSilent(Copy(self.Value))
	return true
end

function ControlMethods:SetOptions(options)
	return self:Refresh(options, true)
end

function ControlMethods:Add(value)
	if not self.Multi then return self:Set(value) end
	local chosen = Copy(self.Value)
	if not table.find(chosen, value) then table.insert(chosen, value) end
	return self:Set(chosen)
end

function ControlMethods:Remove(value)
	if not self.Multi then
		if self.Value == value then return self:SetSilent(nil) end
		return
	end
	local chosen = Copy(self.Value)
	local index = table.find(chosen, value)
	if index then table.remove(chosen, index) end
	return self:Set(chosen)
end

function ControlMethods:Clear()
	return self:Set(self.Multi and {} or nil)
end

function ControlMethods:SetHelp(raw)
	self.Help = Help(raw, self.Name, self.Kind)
	Changed(self)
	return self.Help ~= nil
end

function ControlMethods:GetHelp()
	return Copy(self.Help)
end

function ControlMethods:OpenHelp()
	return self.Window:OpenHelp(self.Help, self.Name, self.Kind)
end

function ControlMethods:IsMounted()
	return self.Tab.Mounted == true
end

function ControlMethods:Mount()
	SelectTab(self.Window, self.Tab)
	return self.Tab.Mounted
end

local function InputBox(parent, name, size, position)
	local box = New("TextBox", parent, {
		Name = name, Size = size, Position = position, Text = "", ClearTextOnFocus = false,
		Font = Enum.Font.GothamMedium, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left
	})
	Paint(box, "BackgroundColor3", "Divider")
	Paint(box, "TextColor3", "Text")
	Paint(box, "PlaceholderColor3", "TextDark")
	Round(box, 6)
	New("UIPadding", box, {PaddingLeft = UDim.new(0, 9), PaddingRight = UDim.new(0, 9)})
	return box
end

local function HelpButton(control, parent)
	local available = control.Help and (control.Window.Config.HelpMode ~= "Complex" or control.Help.Complex)
	if available and not control.HelpButton then
		local button = Round(Button(parent, "Help", "?", UDim2.fromOffset(22, 22), UDim2.new(1, -32, 0, 8), "Divider"), 11)
		button.TextSize = 12
		Paint(button, "TextColor3", "TextDark")
		Connect(control, button.Activated, function() control:OpenHelp() end)
		control.HelpButton = button
	end
	if control.HelpButton then control.HelpButton.Visible = available == true end
	return available and 30 or 0
end

local function PaintOption(button, option, selected)
	Paint(button, "BackgroundColor3", selected and "Selected" or "Main")
	Paint(button, "TextColor3", selected and "Accent" or "TextDark")
	button.Text = (selected and "✓  " or "") .. tostring(option)
end

local function DropdownOptions(control, face)
	-- WK_DROPDOWN_SELECTION_IN_PLACE_V1: keep the live list while changing selection.
	local list = control.OptionList
	local snapshot = control.OptionSnapshot
	local sameOptions = list and list.Parent == face and snapshot and #snapshot == #control.Options
	if sameOptions then
		for index, option in ipairs(control.Options) do
			if snapshot[index] ~= option then sameOptions = false; break end
		end
	end
	if control.Toggled and sameOptions then
		for index, option in ipairs(control.Options) do
			local button = list:FindFirstChild("Option_" .. index)
			if button then
				PaintOption(button, option, control.Multi and table.find(control.Value, option) ~= nil or control.Value == option)
			end
		end
		return
	end
	local scrollPosition = list and list.CanvasPosition or Vector2.zero
	if control.OptionsOwner then Disconnect(control.OptionsOwner) end
	if list then list:Destroy() end
	control.OptionsOwner, control.OptionList, control.OptionSnapshot = nil, nil, nil
	if not control.Toggled then return end
	local header = control.Header or ROW
	list = Scroll(face, "Options", UDim2.new(1, -16, 1, -(header + 8)), UDim2.fromOffset(8, header + 2), 2)
	control.OptionList, control.OptionsOwner, control.OptionSnapshot = list, {Connections = {}}, Copy(control.Options)
	list.UIListLayout.Padding = UDim.new(0, 3)
	for index, option in ipairs(control.Options) do
		local button = Round(Button(list, "Option_" .. index, "", UDim2.new(1, -5, 0, 28), nil, "Main"), 6)
		button.LayoutOrder = index
		button.Font, button.TextSize = Enum.Font.GothamMedium, 12
		button.TextXAlignment, button.TextTruncate = Enum.TextXAlignment.Left, Enum.TextTruncate.AtEnd
		New("UIPadding", button, {PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10)})
		PaintOption(button, option, control.Multi and table.find(control.Value, option) ~= nil or control.Value == option)
		Connect(control.OptionsOwner, button.Activated, function()
			if control.Multi then
				if table.find(control.Value, option) then control:Remove(option) else control:Add(option) end
			else
				control.Toggled = false
				control:Set(option)
			end
		end)
	end
	if #control.Options == 0 then Text(list, "Empty", "No options", UDim2.new(1, 0, 0, 28), nil, 12, "TextDark") end
	if scrollPosition.Y > 0 then
		task.defer(function()
			RunService.Heartbeat:Wait()
			if control.OptionList == list and list.Parent then
				local maxY = math.max(0, list.AbsoluteCanvasSize.Y - list.AbsoluteWindowSize.Y)
				list.CanvasPosition = Vector2.new(0, math.min(scrollPosition.Y, maxY))
			end
		end)
	end
end

local function ColorPicker(control, face)
	local panel = Frame(face, "ColorPanel", UDim2.new(1, -24, 0, 126), UDim2.fromOffset(12, (control.Header or ROW) + 4))
	local square = Button(panel, "SaturationValue", "", UDim2.new(1, -40, 0, 92))
	square.BackgroundTransparency = 0
	Round(square, 6)
	local saturation = Frame(square, "Saturation", UDim2.fromScale(1, 1), nil, nil, 6)
	saturation.BackgroundColor3, saturation.BackgroundTransparency = Color3.new(1, 1, 1), 0
	New("UIGradient", saturation, {Transparency = NumberSequence.new(0, 1)})
	local shade = Frame(square, "Value", UDim2.fromScale(1, 1), nil, nil, 6)
	shade.BackgroundColor3, shade.BackgroundTransparency = Color3.new(0, 0, 0), 0
	New("UIGradient", shade, {Rotation = 90, Transparency = NumberSequence.new(1, 0)})
	local cursor = Round(Frame(square, "Cursor", UDim2.fromOffset(8, 8), nil, "OnAccent", 4), 4)
	cursor.AnchorPoint = Vector2.new(0.5, 0.5)
	Stroke(cursor, "Text")
	local hue = Round(Button(panel, "Hue", "", UDim2.new(0, 24, 0, 92), UDim2.new(1, -24, 0, 0)), 6)
	hue.BackgroundTransparency, hue.BackgroundColor3 = 0, Color3.new(1, 1, 1)
	local colors = {}
	for index = 0, 6 do table.insert(colors, ColorSequenceKeypoint.new(index / 6, Color3.fromHSV(index / 6, 1, 1))) end
	New("UIGradient", hue, {Rotation = 90, Color = ColorSequence.new(colors)})
	local hueCursor = Frame(hue, "Cursor", UDim2.new(1, 4, 0, 3), nil, "Text")
	hueCursor.AnchorPoint = Vector2.new(0, 0.5)
	local hex = InputBox(panel, "Hex", UDim2.new(1, 0, 0, 26), UDim2.fromOffset(0, 100))
	local h, s, v = control.Value:ToHSV()
	local function apply()
		local color = Color3.fromHSV(h, s, v)
		if color:ToHex() ~= control.Value:ToHex() then control:Set(color) end
	end
	local function changeSquare(_, position)
		s = math.clamp((position.X - square.AbsolutePosition.X) / math.max(1, square.AbsoluteSize.X), 0, 1)
		v = 1 - math.clamp((position.Y - square.AbsolutePosition.Y) / math.max(1, square.AbsoluteSize.Y), 0, 1)
		apply()
	end
	local function changeHue(_, position)
		h = math.clamp((position.Y - hue.AbsolutePosition.Y) / math.max(1, hue.AbsoluteSize.Y), 0, 1)
		apply()
	end
	Pointer(control, square, changeSquare, changeSquare)
	Pointer(control, hue, changeHue, changeHue)
	Connect(control, hex.FocusLost, function()
		local value = hex.Text:gsub("#", "")
		if #value == 6 and not value:find("[^%x]") then control:Set(Color3.fromHex(value)) end
		hex.Text = "#" .. control.Value:ToHex():upper()
	end)
	return function()
		panel.Visible = control.Toggled == true
		local nextH, nextS, nextV = control.Value:ToHSV()
		if nextS > 0 and nextV > 0 then h = nextH end
		s, v = nextS, nextV
		square.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
		cursor.Position = UDim2.fromScale(s, 1 - v)
		hueCursor.Position = UDim2.new(0, -2, h, 0)
		if not hex:IsFocused() then hex.Text = "#" .. control.Value:ToHex():upper() end
	end
end

-- Controls that may show a one-line description under their title (config Desc/Content).
local DescKinds = FunctionKinds

local function Middle(header, height)
	return math.floor((header - height) / 2)
end

BuildControl = function(control, parent)
	local kind, config = control.Kind, control.Config
	local plain = kind == "label" or kind == "section" or kind == "profiles"
	local imageButton = kind == "button" and type(config.Image) == "string" and config.Image ~= ""
	local row = Frame(parent, kind, UDim2.new(1, 0, 0, plain and 28 or ROW), nil, not plain and "Second" or nil, not plain and 8 or nil)
	row.LayoutOrder = control.Order
	control.Frame = row
	local face = row
	local rowStroke = not plain and Stroke(row) or nil
	if not plain then
		Surfaces[row] = true
		row.BackgroundTransparency = SurfaceGlass
	end
	if not plain and config.AccentColor then
		local accent = Color(config.AccentColor, Theme.Accent)
		local wash = Frame(face, "AccentWash", UDim2.fromScale(1, 1), nil, nil, 8)
		wash.BackgroundColor3, wash.BackgroundTransparency = accent, 0.88
		New("UIGradient", wash, {Transparency = NumberSequence.new(0, 1)})
		local stripe = Frame(face, "AccentLine", UDim2.new(0, 3, 1, -20), UDim2.fromOffset(0, 10), nil, 2)
		stripe.BackgroundColor3, stripe.BackgroundTransparency = accent, 0
	end
	local title = Text(face, "Title", control.Name, UDim2.new(1, -24, 0, ROW), UDim2.fromOffset(12, 0), 13, kind == "section" and "Accent" or "Text", kind == "section")
	control.TitleLabel = title
	local describable = DescKinds[kind] and not imageButton
	local description
	local render
	if kind == "status" then
		title.Position, title.Size = UDim2.fromOffset(12, 7), UDim2.new(1, -24, 0, 18)
		title.Font, title.TextSize = Enum.Font.GothamBold, 13
		Paint(title, "TextColor3", "Accent")
		local server = Text(face, "Server", control.Content, UDim2.new(1, -24, 0, 17), UDim2.fromOffset(12, 27), 11, "TextDark")
		server.RichText = false
		Frame(face, "Divider", UDim2.new(1, -24, 0, 1), UDim2.fromOffset(12, 48), "Stroke")
		local fields = {}
		for index = 1, 2 do
			local field = Frame(face, "Field_" .. index, UDim2.new(0.5, -16, 0, 60), UDim2.new((index - 1) * 0.5, index == 1 and 12 or 4, 0, 56), "Divider", 8)
			fields[index] = {
				Label = Text(field, "Label", "", UDim2.new(1, -16, 0, 14), UDim2.fromOffset(8, 4), 9, "TextDark"),
				Value = Text(field, "Value", "", UDim2.new(1, -16, 0, 32), UDim2.fromOffset(8, 20), 14, "Text", true),
				Image = Round(New("ImageLabel", field, {Name = "Icon", BackgroundTransparency = 1, Size = UDim2.fromOffset(25, 25), Position = UDim2.fromOffset(8, 23), ScaleType = Enum.ScaleType.Fit}), 6)
			}
			fields[index].Value.TextWrapped, fields[index].Value.TextTruncate, fields[index].Value.RichText = true, Enum.TextTruncate.None, false
		end
		local note = Text(face, "Note", "", UDim2.new(1, -24, 0, 32), UDim2.fromOffset(12, 123), 10, "TextDark")
		note.TextWrapped, note.TextTruncate = true, Enum.TextTruncate.None
		render = function()
			server.Text, note.Text = control.Content, control.Note
			note.Visible = control.Note ~= ""
			row.Size = UDim2.new(1, 0, 0, note.Visible and 150 or 122)
			for index, widgets in ipairs(fields) do
				local field = control.Fields[index] or {}
				local hasImage = type(field.Image) == "string" and field.Image ~= ""
				widgets.Label.Text, widgets.Value.Text = tostring(field.Label or ""), tostring(field.Value or "--")
				widgets.Image.Visible, widgets.Image.Image = hasImage, hasImage and field.Image or ""
				widgets.Value.Position = UDim2.fromOffset(hasImage and 40 or 8, 20)
				widgets.Value.Size = UDim2.new(1, hasImage and -48 or -16, 0, 32)
				Paint(widgets.Value, "TextColor3", field.Tone == "Accent" and "Accent" or "Text")
			end
		end
	elseif kind == "profiles" then
		title.Visible = false
		local profiles = config.Profiles or {}
		row.Size = UDim2.new(1, 0, 0, math.max(0, math.ceil(#profiles / 2) * 132 - 8))
		New("UIGridLayout", row, {CellSize = UDim2.new(0.5, -4, 0, 124), CellPadding = UDim2.fromOffset(8, 8),
			FillDirectionMaxCells = 2, SortOrder = Enum.SortOrder.LayoutOrder})
		for index, profile in ipairs(profiles) do
			local card = Frame(row, "Profile_" .. index, UDim2.new(), nil, "Second", 8)
			card.LayoutOrder = index
			Stroke(card)
			local avatar = Round(New("ImageLabel", card, {Name = "Avatar", Image = profile.Image or "",
				BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 10),
				Size = UDim2.fromOffset(60, 60), ScaleType = Enum.ScaleType.Crop}), 30)
			New("UIStroke", avatar, {Color = Color(profile.AccentColor, Theme.Accent), Thickness = 2})
			local name = Text(card, "Name", profile.Name, UDim2.new(1, -20, 0, 20), UDim2.fromOffset(10, 78), 15, "Text", true)
			local role = Text(card, "Role", profile.Role, UDim2.new(1, -20, 0, 15), UDim2.fromOffset(10, 100), 10, "TextDark")
			name.TextXAlignment, role.TextXAlignment = Enum.TextXAlignment.Center, Enum.TextXAlignment.Center
		end
	elseif kind == "section" then
		row.AutomaticSize = Enum.AutomaticSize.Y
		-- Group heading: accent mark, label, then a rule that fills the rest of the line.
		-- Nothing masks the rule, so the heading stays clean when the panel is transparent.
		local head = Frame(row, "Head", UDim2.new(1, -8, 0, 20), UDim2.fromOffset(4, 8))
		New("UIListLayout", head, {FillDirection = Enum.FillDirection.Horizontal, VerticalAlignment = Enum.VerticalAlignment.Center,
			SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)})
		Frame(head, "Mark", UDim2.fromOffset(3, 14), nil, "Accent", 2).LayoutOrder = 1
		title.Parent, title.LayoutOrder = head, 2
		title.AutomaticSize, title.TextTruncate = Enum.AutomaticSize.X, Enum.TextTruncate.None
		title.Size, title.TextSize = UDim2.fromOffset(0, 20), 13
		local rule = Frame(head, "Rule", UDim2.new(0, 0, 0, 1), nil, "Stroke")
		rule.LayoutOrder = 3
		pcall(New, "UIFlexItem", rule, {FlexMode = Enum.UIFlexMode.Fill})
		render = function(pad)
			head.Size = UDim2.new(1, -8 - pad, 0, 20)
		end
		local holder = Frame(row, "Holder", UDim2.new(1, 0, 0, 0), UDim2.fromOffset(0, 32))
		holder.AutomaticSize = Enum.AutomaticSize.Y
		List(holder, 6)
		control.Holder = holder
		for _, child in ipairs(control.Children) do BuildControl(child, holder) end
	elseif kind == "label" or kind == "paragraph" then
		row.AutomaticSize = Enum.AutomaticSize.Y
		title.TextWrapped, title.TextTruncate = true, Enum.TextTruncate.None
		title.AutomaticSize = Enum.AutomaticSize.Y
		title.Size, title.Position = UDim2.new(1, -8, 0, 18), UDim2.fromOffset(4, 5)
		if kind == "label" then New("UIPadding", face, {PaddingBottom = UDim.new(0, 5)}) end
		if kind == "paragraph" then
			title.Size, title.Position, title.Font = UDim2.new(1, -24, 0, 18), UDim2.fromOffset(12, 10), Enum.Font.GothamBold
			local body = Text(face, "Content", control.Content, UDim2.new(1, -24, 0, 16), UDim2.fromOffset(12, 32), 12, "TextDark")
			body.TextWrapped, body.TextTruncate = true, Enum.TextTruncate.None
			body.AutomaticSize = Enum.AutomaticSize.Y
			New("UIPadding", face, {PaddingBottom = UDim.new(0, 10)})
			local function placeBody()
				body.Position = UDim2.fromOffset(12, title.AbsoluteSize.Y / math.max(0.2, control.Window.ScaleObject.Scale) + 14)
			end
			Connect(control, title:GetPropertyChangedSignal("AbsoluteSize"), placeBody)
			render = function(pad)
				title.Size = UDim2.new(1, -24 - pad, 0, 18)
				body.Text = control.Content
			end
		end
	elseif kind == "button" or kind == "toggle" then
		local hit = Button(face, "Action", "", UDim2.fromScale(1, 1))
		if kind == "button" then
			Connect(control, hit.Activated, function()
				-- Press feedback: flash the card green, then fade back.
				row.BackgroundColor3, rowStroke.Color = Theme.Selected, Theme.Shadow
				Motion(row, {BackgroundColor3 = Theme.Second}, 0.35)
				Motion(rowStroke, {Color = Theme.Stroke}, 0.35)
				Fire(control)
			end)
			if imageButton then
				row.Size, hit.ZIndex = UDim2.new(1, 0, 0, 104), 3
				local artwork = Round(New("ImageLabel", face, {
					Name = "Artwork", Image = config.Image, BackgroundTransparency = 1,
					Position = UDim2.fromOffset(12, 10), Size = UDim2.fromOffset(112, 80),
					ScaleType = Enum.ScaleType.Fit
				}), 8)
				title.TextSize, title.Font, title.TextWrapped, title.TextTruncate = 16, Enum.Font.GothamBold, true, Enum.TextTruncate.None
				local imageText = Text(face, "Description", control.Content, UDim2.new(), nil, 12, "TextDark")
				imageText.TextWrapped, imageText.TextTruncate = true, Enum.TextTruncate.None
				local address = Text(face, "Address", config.LinkText or "", UDim2.new(), nil, 11, "Accent")
				local copyIcon = Frame(face, "CopyIcon", UDim2.fromOffset(18, 18), UDim2.new(1, -30, 0, 78))
				Stroke(Round(Frame(copyIcon, "Back", UDim2.fromOffset(10, 12), UDim2.fromOffset(5, 1)), 2), "TextDark")
				Stroke(Frame(copyIcon, "Front", UDim2.fromOffset(10, 12), UDim2.fromOffset(1, 5), "Second", 2), "Accent")
				render = function(pad)
					local width = face.AbsoluteSize.X / math.max(0.2, control.Window.ScaleObject.Scale)
					local imageWidth = width < 440 and 80 or 112
					local textX = imageWidth + 26
					artwork.Size = UDim2.fromOffset(imageWidth, 80)
					title.Position, title.Size = UDim2.fromOffset(textX, 8), UDim2.new(1, -textX - 16 - pad, 0, 38)
					imageText.Position, imageText.Size = UDim2.fromOffset(textX, 47), UDim2.new(1, -textX - 16 - pad, 0, 29)
					imageText.Text = control.Content
					address.Position, address.Size = UDim2.fromOffset(textX, 80), UDim2.new(1, -textX - 38 - pad, 0, 16)
					copyIcon.Position = UDim2.new(1, -30 - pad, 0, 78)
				end
				Connect(control, face:GetPropertyChangedSignal("AbsoluteSize"), function() if control.Render then control.Render() end end)
			else
				local arrow = Text(face, "Arrow", "›", UDim2.fromOffset(16, ROW), nil, 20, "TextDark", true)
				arrow.TextXAlignment = Enum.TextXAlignment.Center
				render = function(pad, header)
					arrow.Position, arrow.Size = UDim2.new(1, -28 - pad, 0, -1), UDim2.fromOffset(16, header)
				end
			end
		else
			local track = Frame(face, "Switch", UDim2.fromOffset(34, 18), nil, "Track", 9)
			local knob = Frame(track, "Knob", UDim2.fromOffset(14, 14), nil, "Text", 7)
			Connect(control, hit.Activated, function() control:Set(not control.Value) end)
			local placed = false
			render = function(pad, header)
				track.Position = UDim2.new(1, -46 - pad, 0, Middle(header, 18))
				Paint(track, "BackgroundColor3", control.Value and "Accent" or "Track")
				-- An enabled card is tinted green so running features stand out while scrolling.
				Paint(row, "BackgroundColor3", control.Value and "Selected" or "Second")
				Paint(rowStroke, "Color", control.Value and "Shadow" or "Stroke")
				local goal = UDim2.fromOffset(control.Value and 18 or 2, 2)
				if knob.Position ~= goal then
					if placed then Motion(knob, {Position = goal}) else knob.Position = goal end
				end
				placed = true
			end
		end
	elseif kind == "slider" then
		local valueLabel = Text(face, "Value", "", UDim2.fromOffset(72, ROW), nil, 12, "Accent", true)
		valueLabel.TextXAlignment = Enum.TextXAlignment.Right
		local bar = Button(face, "Slider", "", UDim2.new(0.5, -96, 0, 22), UDim2.new(0.5, 0, 0, 8))
		local rail = Frame(bar, "Rail", UDim2.new(1, 0, 0, 4), UDim2.new(0, 0, 0.5, -2), "Track", 2)
		local fill = Frame(rail, "Fill", UDim2.fromScale(0.5, 1), nil, "Accent", 2)
		local knob = Frame(rail, "Knob", UDim2.fromOffset(12, 12), nil, "Text", 6)
		knob.AnchorPoint = Vector2.new(0.5, 0.5)
		local function slide(_, position)
			local alpha = math.clamp((position.X - bar.AbsolutePosition.X) / math.max(1, bar.AbsoluteSize.X), 0, 1)
			local value = control.Min + (control.Max - control.Min) * alpha
			-- A drag reports every mouse move; skip moves that land on the same step.
			local stepped = math.clamp(math.floor(value / control.Increment + 0.5) * control.Increment, control.Min, control.Max)
			if stepped ~= control.Value then control:Set(value) end
		end
		Pointer(control, bar, slide, slide)
		render = function(pad, header)
			local alpha = math.clamp((control.Value - control.Min) / math.max(0.000001, control.Max - control.Min), 0, 1)
			fill.Size = UDim2.fromScale(alpha, 1)
			knob.Position = UDim2.new(alpha, 0, 0.5, 0)
			bar.Position, bar.Size = UDim2.new(0.5, 0, 0, Middle(header, 22)), UDim2.new(0.5, -96 - pad, 0, 22)
			valueLabel.Position, valueLabel.Size = UDim2.new(1, -84 - pad, 0, 0), UDim2.fromOffset(72, header)
			valueLabel.Text = string.format("%.6g", control.Value) .. (config.ValueName and " " .. config.ValueName or "")
		end
	elseif kind == "dropdown" then
		local hit = Button(face, "Expand", "", UDim2.new(1, 0, 0, ROW))
		local chip = New("TextLabel", face, {
			Name = "Value", AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 24),
			AnchorPoint = Vector2.new(1, 0), Font = Enum.Font.GothamMedium, TextSize = 12, RichText = false
		})
		Paint(chip, "BackgroundColor3", "Divider")
		Paint(chip, "TextColor3", "TextDark")
		Round(chip, 6)
		New("UIPadding", chip, {PaddingLeft = UDim.new(0, 9), PaddingRight = UDim.new(0, 9)})
		control.RebuildOptions = function() DropdownOptions(control, face) end
		Connect(control, hit.Activated, function()
			control.Toggled = not control.Toggled
			Changed(control)
			control.RebuildOptions()
		end)
		render = function(pad, header)
			hit.Size = UDim2.new(1, 0, 0, header)
			local count = math.max(1, math.min(5, #control.Options))
			row.Size = UDim2.new(1, 0, 0, control.Toggled and (header + 10 + count * 31) or header)
			chip.Position = UDim2.new(1, -12 - pad, 0, Middle(header, 24))
			local text
			if control.Multi then
				local parts = {}
				for _, value in ipairs(control.Value) do table.insert(parts, tostring(value)) end
				text = #parts > 0 and table.concat(parts, ", ") or "..."
			else
				text = tostring(control.Value)
			end
			local room = (control.Window.CardWidth or 500) * 0.42 - 44 - pad
			chip.Text = Clip(text, math.max(4, math.floor(room / 6.8))) .. (control.Toggled and "  ∧" or "  ∨")
			Paint(chip, "TextColor3", control.Toggled and "Accent" or "TextDark")
		end
	elseif kind == "textbox" then
		local box = InputBox(face, "Input", UDim2.new(0.42, -12, 0, 26), nil)
		box.PlaceholderText = tostring(config.Placeholder or "...")
		Connect(control, box.FocusLost, function(enter)
			control.Value = box.Text
			control.SearchDirty = true
			Fire(control, control.Value, enter)
			if config.TextDisappear then box.Text = "" end
			if control.Window.Query ~= "" then QueueSearch(control.Window) end
		end)
		render = function(pad, header)
			box.Position = UDim2.new(0.58, -pad, 0, Middle(header, 26))
			if not box:IsFocused() then box.Text = control.Value end
		end
	elseif kind == "colorpicker" then
		local swatch = Round(Button(face, "Color", "", UDim2.fromOffset(34, 20), nil), 6)
		swatch.BackgroundTransparency = 0
		-- A light outline keeps a swatch visible when its color matches the row (dark frame/row colors).
		Stroke(swatch, "TextDark").Transparency = 0.45
		local renderPicker
		Connect(control, swatch.Activated, function()
			control.Toggled = not control.Toggled
			if control.Toggled and not renderPicker then renderPicker = ColorPicker(control, face) end
			Changed(control)
		end)
		render = function(pad, header)
			swatch.Position = UDim2.new(1, -46 - pad, 0, Middle(header, 20))
			swatch.BackgroundColor3 = control.Value
			row.Size = UDim2.new(1, 0, 0, control.Toggled and header + 140 or header)
			if renderPicker then renderPicker() end
		end
	end
	control.Render = function()
		local pad = HelpButton(control, face)
		local header = ROW
		if describable then
			local text = control.Content
			if text ~= "" and not description then
				description = Text(face, "Desc", "", UDim2.new(1, -24, 0, 14), UDim2.fromOffset(12, 27), 11, "TextDark")
				description.RichText = false
			end
			if description then
				description.Visible, description.Text = text ~= "", text
				if text ~= "" then header = ROW_DESC end
			end
		end
		control.Header = header
		title.Text = control.Name
		if describable then
			local reserved = (kind == "textbox" or kind == "dropdown") and 0.58 or (kind == "slider" and 0.5 or 1)
			local width = reserved == 1 and -70 - pad or -20 - pad
			title.Size = UDim2.new(reserved, width, 0, header == ROW and ROW or 18)
			title.Position = UDim2.fromOffset(12, header == ROW and 0 or 8)
			if description then description.Size = UDim2.new(reserved, width, 0, 14) end
			if header ~= ROW and kind ~= "dropdown" and kind ~= "colorpicker" then row.Size = UDim2.new(1, 0, 0, header) end
		end
		if render then render(pad, header) end
	end
	control.Render()
end

local InitialKinds = {toggle = true, slider = true, dropdown = true, colorpicker = true}
local function Initialize(control)
	if not control.Initialized and InitialKinds[control.Kind] then control:Set(Copy(control.Value)) end
end

local function AddControl(target, kind, raw, content, multi)
	local tab = target.Tab or target
	local window = tab.Window
	local config = type(raw) == "table" and raw or {Name = raw}
	local name = tostring((kind == "label" and config.Text) or config.Name or config.Title or config[1] or kind)
	local parent = target.Kind == "section" and target or nil
	local siblings = parent and parent.Children or tab.Roots
	local control = setmetatable({
		Kind = kind, Type = kind, Name = name, Text = name, Config = config,
		Window = window, Tab = tab, Parent = parent, Order = #siblings + 1,
		Children = {}, Connections = {}, SearchDirty = true, Save = config.Save == true,
		Content = tostring(content or config.Content or config.Desc or config.Description or config[2] or ""),
		Fields = Copy(config.Fields or {}), Note = tostring(config.Note or ""),
		Help = Help(config.Help == nil and window.Config.AutoHelp or config.Help, name, kind),
		Multi = multi or config.Multi == true, Options = Copy(config.Options or {}), Toggled = false,
		Min = tonumber(config.Min) or 0, Max = tonumber(config.Max) or 100,
		Increment = math.max(0.000001, math.abs(tonumber(config.Increment) or 1))
	}, ControlMethods)
	if control.Min > control.Max then control.Min, control.Max = control.Max, control.Min end
	table.insert(siblings, control)
	table.insert(tab.Controls, control)
	local default = config.Default
	if kind == "colorpicker" then default = Color(default, Color3.new(1, 1, 1)) end
	if kind ~= "label" and kind ~= "paragraph" and kind ~= "section" and kind ~= "button" and kind ~= "profiles" and kind ~= "status" then control:SetSilent(default) end
	if config.Flag then OrionLib.Flags[config.Flag] = control end
	if tab.Mounted then
		BuildControl(control, parent and parent.Holder or tab.Container)
		Initialize(control)
	elseif InitialKinds[kind] then
		if window.HydrationStarted then task.spawn(Initialize, control)
		else table.insert(window.PendingInitializers, control) end
	end
	if window.Query ~= "" then QueueSearch(window) end
	return control
end

for method, kind in pairs({
	AddLabel = "label", AddParagraph = "paragraph", AddSection = "section", AddButton = "button",
	AddToggle = "toggle", AddSlider = "slider", AddDropdown = "dropdown", AddDropdown2 = "dropdown",
	AddTextbox = "textbox", AddColorpicker = "colorpicker", AddProfiles = "profiles", AddStatus = "status"
}) do
	local multi = method == "AddDropdown2"
	local function add(target, raw, content) return AddControl(target, kind, raw, content, multi) end
	TabMethods[method], ControlMethods[method] = add, add
end

UnmountTab = function(tab)
	if not tab.Mounted then return end
	if ActivePointer and ActivePointer.Owner.Tab == tab then ActivePointer.Stop() end
	tab.ScrollPosition = tab.Container.CanvasPosition
	for _, control in ipairs(tab.Controls) do
		Disconnect(control)
		if control.OptionsOwner then Disconnect(control.OptionsOwner) end
		control.Render, control.RebuildOptions, control.OptionsOwner, control.OptionList = nil, nil, nil, nil
		control.HelpButton, control.TitleLabel, control.Holder, control.Toggled = nil, nil, nil, false
		if control.Frame then control.Frame:Destroy() end
		control.Frame = nil
	end
	PruneThemeObjects()
	tab.Mounted, tab.Evictions = false, tab.Evictions + 1
end

MountTab = function(tab)
	if tab.Mounted then return end
	tab.Mounted, tab.Mounts = true, tab.Mounts + 1
	for _, control in ipairs(tab.Roots) do BuildControl(control, tab.Container) end
	task.defer(function()
		if tab.Mounted and OrionLib:IsRunning() then tab.Container.CanvasPosition = tab.ScrollPosition or Vector2.zero end
	end)
end

local function EnforceCache(window)
	if not window.Config.LazyTabs then return end
	local mounted = {}
	for _, tab in ipairs(window.Tabs) do if tab.Mounted then table.insert(mounted, tab) end end
	table.sort(mounted, function(a, b) return a.LastUsed < b.LastUsed end)
	local count = #mounted
	for _, tab in ipairs(mounted) do
		if count <= window.CacheLimit then break end
		if tab ~= window.ActiveTab and not tab.KeepMounted then
			UnmountTab(tab)
			count -= 1
		end
	end
end

local function PaintTab(window, tab)
	local selected = tab == window.ActiveTab
	tab.Button.BackgroundTransparency = (selected or tab.Hovered) and 0 or 1
	Paint(tab.Button, "BackgroundColor3", selected and "Selected" or "Divider")
	Paint(tab.Title, "TextColor3", selected and "Text" or "TextDark")
	tab.Title.Font = selected and Enum.Font.GothamBold or Enum.Font.GothamMedium
	if tab.Icon then Paint(tab.Icon, "ImageColor3", selected and "Accent" or "TextDark") end
end

local function PaintTabs(window)
	for _, tab in ipairs(window.Tabs) do PaintTab(window, tab) end
	local active = window.ActiveTab
	window.Indicator.Visible = active ~= nil
	if active then
		if window.Indicator.Parent ~= active.Button then
			-- The accent bar grows into the newly selected tab.
			window.Indicator.Parent = active.Button
			window.Indicator.Size = UDim2.fromOffset(3, 4)
			Motion(window.Indicator, {Size = UDim2.fromOffset(3, 16)}, 0.18)
		end
		window.PageTitle.Text = active.Name
		PaintSummary(window)
	end
end

SelectTab = function(window, tab)
	if not tab then return end
	window.ActiveTab = tab
	window.TouchCount += 1
	tab.LastUsed = window.TouchCount
	MountTab(tab)
	for _, item in ipairs(window.Tabs) do item.Container.Visible = item == tab and not window.Minimized end
	PaintTabs(window)
	EnforceCache(window)
end

SearchWindow = function(window)
	local query = string.lower(window.Query):gsub("^%s+", ""):gsub("%s+$", "")
	local first, total = nil, 0
	for _, tab in ipairs(window.Tabs) do
		local count = 0
		local function match(control)
			if control.SearchDirty then
				control.Search = SearchText(tab.Name, control.Parent and control.Parent.Name, control.Name, control.Content, control.Value, control.Options, control.Help)
				control.SearchDirty = false
			end
			local visible = query == "" or control.Search:find(query, 1, true) ~= nil
			local childMatch = false
			for _, child in ipairs(control.Children) do childMatch = match(child) or childMatch end
			if control.Kind == "section" and #control.Children > 0 then visible = childMatch end
			if control.Frame then control.Frame.Visible = visible end
			if visible and control.Kind ~= "section" then count += 1 end
			return visible
		end
		for _, control in ipairs(tab.Roots) do match(control) end
		tab.Matches = count
		tab.Button.Visible = query == "" or count > 0
		if tab.Button.Visible and not first then first = tab end
		tab.Empty.Visible = query ~= "" and count == 0
		total += count
	end
	if first and window.ActiveTab and not window.ActiveTab.Button.Visible then
		SelectTab(window, first)
		-- The selected tab may have been unmounted during the first pass.
		SearchWindow(window)
		return
	end
	window.SearchClear.Visible = query ~= ""
	window.SearchHint.Text = query ~= "" and (tostring(total) .. " matches") or "WUKONG HUD"
end

function WindowMethods:MakeTab(raw)
	local config = raw or {}
	local name = tostring(config.Name or config.Title or config[1] or "Tab")
	local tab = setmetatable({
		Name = name, Window = self, Roots = {}, Controls = {}, Mounted = false,
		Mounts = 0, Evictions = 0, LastUsed = 0, KeepMounted = config.KeepMounted == true,
	}, TabMethods)
	local button = Round(Button(self.TabHolder, "Tab_" .. name:gsub("[^%w_%-]", "_"), "", UDim2.new(1, 0, 0, 32), nil, "Divider"), 6)
	button.BackgroundTransparency = 1
	button.LayoutOrder = #self.Tabs + 1
	tab.Button = button
	-- A leading emoji becomes the tab icon; the rest of the name is the label.
	local glyph, label = name:match("^([\128-\255][^%s]*)%s+(.+)$")
	if glyph then
		local ok, codepoint = pcall(utf8.codepoint, glyph, 1)
		if not ok or codepoint < 0x2000 then glyph, label = nil, nil end
	end
	local left = 12
	if glyph then
		local icon = Text(button, "Glyph", glyph, UDim2.fromOffset(20, 32), UDim2.fromOffset(10, 0), 14, "Text")
		icon.TextXAlignment, icon.TextTruncate, icon.RichText = Enum.TextXAlignment.Center, Enum.TextTruncate.None, false
		left = 36
	elseif type(config.Icon) == "string" and config.Icon ~= "" then
		tab.Icon = New("ImageLabel", button, {
			Name = "Ico", BackgroundTransparency = 1, Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(12, 8),
			Image = Icons[config.Icon] or config.Icon
		})
		left = 36
	end
	tab.Left = left
	tab.Title = Text(button, "Title", label or name, UDim2.new(1, -left - 6, 1, 0), UDim2.fromOffset(left, 0), 13, "TextDark")
	tab.Container = Scroll(self.Main, "ItemContainer", self.Content.Size, self.Content.Position, nil, 6)
	Pad(tab.Container, 2, 14, 14, 14)
	tab.Container.Visible = false
	tab.Container.ZIndex = 2
	tab.Empty = Text(tab.Container, "EmptyState", "No matching functions", UDim2.new(1, 0, 0, 44), nil, 13, "TextDark")
	tab.Empty.Visible, tab.Empty.LayoutOrder = false, -1
	table.insert(self.Tabs, tab)
	Connect(self, button.Activated, function()
		SelectTab(self, tab)
		SearchWindow(self)
	end)
	Hover(self, button, function(inside)
		tab.Hovered = inside
		PaintTab(self, tab)
	end)
	if not self.ActiveTab then SelectTab(self, tab)
	else
		PaintTab(self, tab)
		if not self.Config.LazyTabs or tab.KeepMounted then MountTab(tab) end
	end
	return tab
end

function WindowMethods:GetTabCacheStats()
	local result = {
		enabled = self.Config.LazyTabs == true, finalized = self.Finalized == true,
		limit = self.CacheLimit, total = #self.Tabs, mounted = 0, mountedNames = {}, mounts = 0, evictions = 0,
		active = self.ActiveTab and self.ActiveTab.Name, connections = #OrionLib.Connections
	}
	for _, tab in ipairs(self.Tabs) do
		result.mounts += tab.Mounts
		result.evictions += tab.Evictions
		if tab.Mounted then
			result.mounted += 1
			table.insert(result.mountedNames, tab.Name)
		end
	end
	return result
end

function WindowMethods:FinalizeLazyTabs()
	self.Finalized = true
	EnforceCache(self)
	return self:GetTabCacheStats()
end

function WindowMethods:StartLazyCallbackHydration(batchSize, onComplete)
	if self.HydrationStarted then return false end
	self.HydrationStarted = true
	local batch = math.clamp(math.floor(tonumber(batchSize) or 4), 1, 12)
	task.spawn(function()
		local running = 0
		for index, control in ipairs(self.PendingInitializers) do
			if not OrionLib:IsRunning() then return end
			running += 1
			task.spawn(function()
				Initialize(control)
				running -= 1
			end)
			if index % batch == 0 then RunService.Heartbeat:Wait() end
		end
		table.clear(self.PendingInitializers)
		local deadline = os.clock() + 8
		while running > 0 and os.clock() < deadline and OrionLib:IsRunning() do RunService.Heartbeat:Wait() end
		self.HydrationFinished = true
		if OrionLib:IsRunning() and type(onComplete) == "function" then
			local ok, err = pcall(onComplete)
			if not ok then warn("Wukong UI initialization: " .. tostring(err)) end
		end
	end)
	return true
end

local DefaultPreferences = {
	Schema = 9,
	-- Colors come from the named preset; CustomAccent swaps in Accent and re-derives its shades.
	-- CustomBase rebuilds every surface (frame, panel, rows, borders) from one Base color.
	Appearance = {Theme = "Default", Scale = 1, ReduceMotion = false, Transparency = 0, RowTransparency = 0,
		CustomAccent = false, Accent = Palette.Accent, CustomBase = false, Base = Palette.Second},
	Background = {Enabled = false, Source = "", Visibility = 0.5},
	Dock = {ToggleMode = "External", DrawerSize = 200, PanelWidth = 560, PanelHeight = 470},
	Notifications = {Enabled = true, DefaultDuration = 3, MaxVisible = 4},
	Status = {Enabled = true, Scale = 1, OffsetX = 0, Collapsed = false}
}

local function MigratePreferences(value)
	local stored = Copy(value or {})
	if (tonumber(stored.Schema) or 0) < 8 then
		-- Press feedback is part of the B2 look; the old default had motion off.
		stored.Appearance = stored.Appearance or {}
		stored.Appearance.ReduceMotion = false
	end
	if (tonumber(stored.Schema) or 0) < 9 and type(stored.Appearance) == "table" then
		-- Schema 8 saved the whole palette; colors now come from the preset, so drop the old accent.
		stored.Appearance.Accent, stored.Appearance.CustomAccent = nil, nil
	end
	stored.Schema = DefaultPreferences.Schema
	return Merge(Copy(DefaultPreferences), stored)
end

SavePreferences = function(window)
	if not window.Settings.Enabled or window.Settings.Save == false then return false end
	window.SavePending = false
	return WriteJson(window.Folder, window.PreferencePath, window.Preferences)
end

local function PreferenceChanged(window, path, value, skipSave)
	if type(window.Settings.OnChanged) == "function" then
		local ok, err = pcall(window.Settings.OnChanged, path, Copy(value), Copy(window.Preferences), skipSave)
		if not ok then warn("Wukong UI preferences: " .. tostring(err)) end
	end
	if not skipSave and not window.SavePending then
		window.SavePending = true
		task.delay(0.3, function() if OrionLib:IsRunning() and window.SavePending then SavePreferences(window) end end)
	end
end

function WindowMethods:GetUiPreferences()
	return Copy(self.Preferences)
end

function WindowMethods:GetUiPreference(path)
	local value = self.Preferences
	for key in tostring(path):gmatch("[^%.]+") do value = type(value) == "table" and value[key] or nil end
	return Copy(value)
end

function WindowMethods:SetUiPreference(path, value, skipSave)
	local parts = string.split(tostring(path), ".")
	local target = self.Preferences
	for index = 1, #parts - 1 do target = type(target) == "table" and target[parts[index]] or nil end
	local key = parts[#parts]
	if type(target) ~= "table" or target[key] == nil then return false end
	Merge(target, {[key] = value})
	ApplyPreferences(self, path)
	PreferenceChanged(self, path, target[key], skipSave)
	return true
end

function WindowMethods:ApplyUiPreferences(value, skipSave)
	if type(value) ~= "table" then return false end
	Merge(self.Preferences, value)
	ApplyPreferences(self)
	PreferenceChanged(self, "*", self.Preferences, skipSave)
	return true
end

function WindowMethods:SaveUiPreferences()
	return SavePreferences(self)
end

function WindowMethods:LoadUiPreferences()
	local stored = ReadJson(self.PreferencePath)
	if not stored then return false, "UI preference file is unavailable" end
	self.Preferences = MigratePreferences(stored)
	ApplyPreferences(self)
	PreferenceChanged(self, "*", self.Preferences, true)
	return true
end

function WindowMethods:ResetUiPreferences(skipSave)
	self.Preferences = Copy(DefaultPreferences)
	self.Position = nil
	ApplyPreferences(self)
	PreferenceChanged(self, "reset", self.Preferences, skipSave)
	return Copy(self.Preferences)
end

function WindowMethods:SetAppearance(value, skipSave)
	return self:ApplyUiPreferences({Appearance = value}, skipSave)
end

local function ChangeAppearance(window, path, values, skipSave)
	Merge(window.Preferences.Appearance, values)
	ApplyPreferences(window, path)
	PreferenceChanged(window, path, window.Preferences.Appearance, skipSave)
	return true
end

-- Picking a preset drops the custom accent; SetAccentColor(nil) goes back to the preset's accent.
function WindowMethods:SetTheme(name, skipSave)
	if type(name) ~= "string" or not OrionLib.Themes[name] then return false end
	return ChangeAppearance(self, "Appearance.Theme", {Theme = name, CustomAccent = false, CustomBase = false}, skipSave)
end

function WindowMethods:SetAccentColor(color, skipSave)
	local resolved = color ~= nil and Color(color) or nil
	return ChangeAppearance(self, "Appearance.Accent", {CustomAccent = resolved ~= nil, Accent = resolved or Theme.Accent}, skipSave)
end

-- One color for the whole menu body: it becomes the row color, the frame and panel step darker from it.
-- nil goes back to the theme's surfaces.
function WindowMethods:SetBaseColor(color, skipSave)
	local resolved = color ~= nil and Color(color) or nil
	return ChangeAppearance(self, "Appearance.Base", {CustomBase = resolved ~= nil, Base = resolved or Theme.Second}, skipSave)
end

function WindowMethods:GetThemeColor(key)
	return Theme[key]
end

function WindowMethods:GetAppearance()
	return Copy(self.Preferences.Appearance)
end

local function Viewport()
	return workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
end

local function Insets()
	local ok, top, bottom = pcall(GuiService.GetGuiInset, GuiService)
	return ok and top or Vector2.zero, ok and bottom or Vector2.zero
end

local function ClampPosition(position, size)
	local viewport, top, bottom = Viewport(), Insets()
	local left, upper = math.max(8, top.X + 6), math.max(8, top.Y + 6)
	return Vector2.new(
		math.clamp(position.X, left, math.max(left, viewport.X - size.X - bottom.X - 8)),
		math.clamp(position.Y, upper, math.max(upper, viewport.Y - size.Y - bottom.Y - 8))
	)
end

local function LayoutToggle(window)
	local position = ClampPosition(Vector2.new(window.ToggleX, window.ToggleY), Vector2.new(TOGGLE_SIZE, TOGGLE_SIZE))
	window.ToggleX, window.ToggleY = position.X, position.Y
	window.Toggle.Position = UDim2.fromOffset(position.X, position.Y)
end

LayoutWindow = function(window)
	local prefs, viewport = window.Preferences, Viewport()
	local top, bottom = Insets()
	local sidebar = math.clamp(prefs.Dock.DrawerSize, 170, 260)
	local panel = math.clamp(prefs.Dock.PanelWidth, 360, 860)
	local width = sidebar + panel
	local height = math.clamp(prefs.Dock.PanelHeight, 320, 700)
	local shown = window.Minimized and TOP_BAR or height
	local scale = math.min(prefs.Appearance.Scale, (viewport.X - top.X - bottom.X - 24) / width, (viewport.Y - top.Y - bottom.Y - 24) / height)
	scale = math.max(0.2, scale)
	window.ScaleObject.Scale = scale
	window.Main.Size = UDim2.fromOffset(width, shown)
	local size = Vector2.new(width * scale, shown * scale)
	local position = window.Position or Vector2.new((viewport.X - size.X) / 2, (viewport.Y - height * scale) / 2)
	position = ClampPosition(position, size)
	window.Main.Position = UDim2.fromOffset(math.floor(position.X), math.floor(position.Y))
	if window.Position then window.Position = position end
	window.Drawer.Size = UDim2.new(0, sidebar, 1, -TOP_BAR)
	-- Collapsed to the title bar: hide every body part. The sidebar footer is anchored to the bottom and
	-- the page cards sit below the bar, so left visible they slide up into (or peek under) the bar.
	local expanded = not window.Minimized
	window.Panel.Visible, window.Drawer.Visible, window.Content.Visible = expanded, expanded, expanded
	window.PageTitle.Visible, window.PageSub.Visible = expanded, expanded
	window.Panel.Position, window.Panel.Size = UDim2.fromOffset(sidebar, TOP_BAR), UDim2.new(1, -sidebar - 8, 1, -TOP_BAR - 8)
	window.PageTitle.Position = UDim2.fromOffset(sidebar + 18, TOP_BAR + 9)
	window.PageTitle.Size = UDim2.new(1, -sidebar - 36, 0, 20)
	window.PageSub.Position = UDim2.fromOffset(sidebar + 18, TOP_BAR + 30)
	window.PageSub.Size = UDim2.new(1, -sidebar - 36, 0, 14)
	window.Content.Position = UDim2.fromOffset(sidebar, TOP_BAR + PAGE_HEADER)
	window.Content.Size = UDim2.new(1, -sidebar - 8, 1, -TOP_BAR - PAGE_HEADER - 8)
	for _, tab in ipairs(window.Tabs) do
		tab.Container.Position, tab.Container.Size = window.Content.Position, window.Content.Size
		tab.Container.Visible = expanded and tab == window.ActiveTab
	end
	-- Dropdown chips clip their text to the card width; refresh them only when it changes.
	local cardWidth = panel - 36
	if window.CardWidth ~= cardWidth then
		window.CardWidth = cardWidth
		for _, tab in ipairs(window.Tabs) do
			for _, control in ipairs(tab.Controls) do
				if control.Kind == "dropdown" and control.Render then control.Render() end
			end
		end
	end
	LayoutToggle(window)
end

local function RefreshTheme()
	for object, bindings in pairs(OrionLib.ThemeObjects) do
		if object.Parent then
			for property, key in pairs(bindings) do object[property] = Theme[key] end
		else OrionLib.ThemeObjects[object] = nil end
	end
	for _, window in ipairs(Windows) do
		if window.EdgeGradient then
			window.EdgeGradient.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Theme.Accent), ColorSequenceKeypoint.new(0.2, Theme.Stroke), ColorSequenceKeypoint.new(1, Theme.Stroke)
			})
		end
		PaintTabs(window)
		for _, tab in ipairs(window.Tabs) do
			for _, control in ipairs(tab.Controls) do if control.Render then control.Render() end end
		end
	end
end

-- Menu transparency drives the shell and the panel; rows (function bars) have their own slider.
-- With a background image the panel turns partly see-through so the picture shows under the page too.
local function ApplySurfaces(window)
	local glass = window.Preferences.Appearance.Transparency
	local background = window.Preferences.Background
	local image = background.Enabled and window.BackdropAsset ~= nil
	local visibility = math.clamp(tonumber(background.Visibility) or 0.5, 0.1, 1)
	window.Main.BackgroundTransparency = glass
	window.Backdrop.Visible = image
	window.Backdrop.ImageTransparency = 1 - visibility * (1 - glass)
	window.Panel.BackgroundTransparency = image and math.max(glass, 0.15 + 0.55 * visibility) or glass
	SurfaceGlass = window.Preferences.Appearance.RowTransparency
	for row in pairs(Surfaces) do
		if row.Parent then row.BackgroundTransparency = SurfaceGlass else Surfaces[row] = nil end
	end
end

local function RequestFunction()
	if type(request) == "function" then return request end
	if type(http_request) == "function" then return http_request end
	if type(syn) == "table" and type(syn.request) == "function" then return syn.request end
	return nil
end

local function IsFile(path)
	if type(isfile) ~= "function" then return false end
	local ok, exists = pcall(isfile, path)
	return ok and exists == true
end

-- Background source: a Roblox image id or link, an executor workspace file, or an http(s) PNG/JPG.
-- A downloaded picture is saved once under the config folder (only the image, never code).
local function ResolveBackdrop(window, source)
	local id = source:match("^%d+$") or source:match("^rbxassetid://(%d+)$") or source:match("[?&]id=(%d+)")
		or source:match("roblox%.com/[%w%-_]+/(%d+)")
	if id then return "rbxassetid://" .. id end
	if source:match("^rbxasset://") then return source end
	if type(getcustomasset) ~= "function" then return nil, "executor has no getcustomasset" end
	local path = source
	if source:match("^https?://") then
		local hash = 0
		for index = 1, #source do hash = (hash * 31 + source:byte(index)) % 1000000007 end
		local folder = window.Folder .. "/Backgrounds"
		path = nil
		for _, extension in ipairs({".png", ".jpg"}) do
			if IsFile(folder .. "/" .. hash .. extension) then path = folder .. "/" .. hash .. extension end
		end
		if not path then
			local send = RequestFunction()
			if not send or type(writefile) ~= "function" then return nil, "executor cannot download images" end
			local ok, response = pcall(send, {Url = source, Method = "GET"})
			if not ok then return nil, tostring(response) end
			local code = type(response) == "table" and tonumber(response.StatusCode or response.status_code)
			if code and code >= 400 then return nil, "HTTP " .. code end
			local body = type(response) == "table" and (response.Body or response.body) or nil
			if type(body) ~= "string" or body == "" then return nil, "empty response" end
			local extension = (body:sub(1, 4) == "\137PNG" and ".png") or (body:sub(1, 3) == "\255\216\255" and ".jpg") or nil
			if not extension then return nil, "link is not a PNG/JPG image" end
			if type(makefolder) == "function" then
				pcall(makefolder, window.Folder)
				pcall(makefolder, folder)
			end
			path = folder .. "/" .. hash .. extension
			local written, err = pcall(writefile, path, body)
			if not written then return nil, tostring(err) end
		end
	elseif not IsFile(path) then
		return nil, "file not found"
	end
	local ok, asset = pcall(getcustomasset, path)
	if ok and type(asset) == "string" and asset ~= "" then return asset end
	return nil, tostring(asset)
end

local function UpdateBackdrop(window)
	local background = window.Preferences.Background
	local source = background.Enabled and tostring(background.Source or ""):match("^%s*(.-)%s*$") or ""
	if source == window.BackdropSource then return end
	local revision = (window.BackdropRevision or 0) + 1
	window.BackdropSource, window.BackdropAsset, window.BackdropRevision = source, nil, revision
	window.Backdrop.Image = ""
	if source == "" then return end
	task.spawn(function()
		local asset, err = ResolveBackdrop(window, source)
		if not OrionLib:IsRunning() or window.BackdropRevision ~= revision then return end
		if asset then
			window.BackdropAsset, window.Backdrop.Image = asset, asset
		else
			local template = type(Language.Notify_UIBackgroundFailed) == "string" and Language.Notify_UIBackgroundFailed or "Background image failed: %s"
			local ok, message = pcall(string.format, template, tostring(err))
			pcall(OrionLib.New, OrionLib, ok and message or template, 4)
		end
		ApplySurfaces(window)
	end)
end

-- Preferences that only move transparency, the picture or the size skip the full repaint:
-- a slider drag changes them many times a second.
local SurfacePaths = {["Appearance.Transparency"] = true, ["Appearance.RowTransparency"] = true, ["Background.Visibility"] = true}
local BackdropPaths = {["Background.Enabled"] = true, ["Background.Source"] = true}
local QuietPaths = {["Notifications.Enabled"] = true, ["Status.Enabled"] = true, ["Status.Scale"] = true,
	["Status.OffsetX"] = true, ["Status.Collapsed"] = true}
local BaseSurfaces = {"Rail", "Main", "Second", "Divider", "Stroke", "Track", "TextDark"}

ApplyPreferences = function(window, path)
	local appearance = window.Preferences.Appearance
	appearance.Scale = math.clamp(tonumber(appearance.Scale) or 1, 0.7, 1.35)
	appearance.Transparency = math.clamp(tonumber(appearance.Transparency) or 0, 0, 0.8)
	if not OrionLib.Themes[appearance.Theme] then appearance.Theme = "Default" end
	appearance.RowTransparency = math.clamp(tonumber(appearance.RowTransparency) or 0, 0, 0.9)
	if QuietPaths[path] then return end
	if SurfacePaths[path] then return ApplySurfaces(window) end
	if BackdropPaths[path] then
		UpdateBackdrop(window)
		return ApplySurfaces(window)
	end
	if path == "Appearance.Scale" then return LayoutWindow(window) end
	OrionLib.MotionConfig.Reduced = appearance.ReduceMotion
	if path == "Appearance.ReduceMotion" then return end
	Theme = Copy(OrionLib.Themes[appearance.Theme])
	if appearance.CustomAccent then Theme.Accent = appearance.Accent end
	if appearance.CustomBase then
		-- The picked color is the row color; brightness is capped so the light text stays readable.
		local hue, saturation, value = appearance.Base:ToHSV()
		local base = BuildTheme(Theme.Accent, hue, math.min(saturation / 0.9, 1), math.clamp(value / 0.18, 0.45, 2.2))
		for _, key in ipairs(BaseSurfaces) do Theme[key] = base[key] end
	end
	DeriveAccent(Theme)
	OrionLib.SelectedTheme = appearance.Theme
	RefreshTheme()
	UpdateBackdrop(window)
	ApplySurfaces(window)
	LayoutWindow(window)
end

function WindowMethods:SetMenuVisible(visible)
	self.Visible = visible == true
	self.Main.Visible = self.Visible
	if not self.Visible then
		self:CloseHelp()
		if ActivePointer and ActivePointer.Owner.Window == self then ActivePointer.Stop() end
	end
	return self.Visible
end

function WindowMethods:ToggleMenu()
	return self:SetMenuVisible(not self.Visible)
end

function WindowMethods:SetScale(value)
	self:SetUiPreference("Appearance.Scale", tonumber(value) or 1)
	return self:GetScale()
end

function WindowMethods:GetScale()
	return self.Preferences.Appearance.Scale
end

-- "Name | Premium | Game" renders as a bold title followed by small chips.
local function SetWindowTitle(window, name)
	local parts = {}
	for part in tostring(name):gmatch("[^|]+") do
		part = part:gsub("^%s+", ""):gsub("%s+$", "")
		if part ~= "" then table.insert(parts, part) end
	end
	local first = parts[1] or tostring(name)
	-- A leading emoji ("🐒 Wukong HUD") moves into the logo slot before the title.
	local glyph, rest = first:match("^([\128-\255][^%s]*)%s+(.+)$")
	local logo = nil
	if glyph then
		local ok, codepoint = pcall(utf8.codepoint, glyph, 1)
		if ok and codepoint >= 0x2000 then first, logo = rest, glyph end
	end
	window.Logo.Text, window.Logo.Visible = logo or "", logo ~= nil
	window.Title.Text = first
	for index = 2, math.max(#parts, #window.Chips + 1) do
		local text, chip = parts[index], window.Chips[index - 1]
		-- The first chip is the access tier: bold capitals and an outline so Free / Premium reads at a glance.
		-- Both chips share one height so they sit on the same line as the title.
		local tier = index == 2
		if text and not chip then
			chip = Round(New("TextLabel", window.TitleRow, {
				Name = tier and "Tier" or "Chip", AutomaticSize = Enum.AutomaticSize.X, Size = UDim2.fromOffset(0, 22),
				Font = tier and Enum.Font.GothamBlack or Enum.Font.GothamMedium, TextSize = tier and 12 or 11,
				RichText = false, LayoutOrder = index
			}), tier and 11 or 7)
			local pad = tier and 10 or 8
			New("UIPadding", chip, {PaddingLeft = UDim.new(0, pad), PaddingRight = UDim.new(0, pad)})
			if tier then
				window.TierStroke = Stroke(chip, "Accent")
				window.TierStroke.Transparency = 0.2
			end
			window.Chips[index - 1] = chip
		end
		if text and tier then
			-- Drop a leading emoji: some (🆓) have no glyph in Roblox fonts and draw as a box.
			local glyph, rest = text:match("^([\128-\255][^%s]*)%s+(.+)$")
			if glyph then text = rest end
			text = text:upper()
		end
		if chip then
			chip.Visible, chip.Text = text ~= nil, text or ""
			local premium = tier and text ~= nil and text:lower():find("premium", 1, true) ~= nil
			Paint(chip, "BackgroundColor3", premium and "GoldBack" or tier and "Selected" or "Divider")
			Paint(chip, "TextColor3", premium and "Gold" or tier and "Accent" or "TextDark")
			if tier and window.TierStroke then Paint(window.TierStroke, "Color", premium and "Gold" or "Accent") end
		end
	end
end

function WindowMethods:SetName(name)
	if name == nil or tostring(name) == "" then return false end
	self.Name = tostring(name)
	SetWindowTitle(self, self.Name)
	return true
end

function WindowMethods:GetName()
	return self.Name
end

function WindowMethods:SetDockLayoutConfig(config)
	config = type(config) == "table" and config or {}
	Merge(self.Preferences.Dock, config)
	if tonumber(config.LegacyToggleX) then self.ToggleX = tonumber(config.LegacyToggleX) end
	if tonumber(config.LegacyToggleY) then self.ToggleY = tonumber(config.LegacyToggleY) end
	if config.Icon then self.ToggleIcon.Image = Icons[config.Icon] or config.Icon end
	if type(config.OnLegacyToggleMoved) == "function" then self.OnToggleMoved = config.OnLegacyToggleMoved end
	LayoutWindow(self)
	return self:GetDockLayoutConfig()
end

function WindowMethods:GetDockLayoutConfig()
	local result = Copy(self.Preferences.Dock)
	result.ToggleMode, result.LegacyToggleX, result.LegacyToggleY = "External", self.ToggleX, self.ToggleY
	return result
end

function WindowMethods:ResetDockLayout()
	self.Position = nil
	self.Preferences.Dock = Copy(DefaultPreferences.Dock)
	LayoutWindow(self)
	return self:GetDockLayoutConfig()
end
WindowMethods.SetDockBarConfig = WindowMethods.SetDockLayoutConfig
WindowMethods.GetDockBarConfig = WindowMethods.GetDockLayoutConfig
WindowMethods.ResetDockBarPosition = WindowMethods.ResetDockLayout

function WindowMethods:SetToggleButtonMode()
	return "External"
end
WindowMethods.GetToggleButtonMode = WindowMethods.SetToggleButtonMode

function WindowMethods:SetToggleKey(key)
	self.ToggleKey = typeof(key) == "EnumItem" and key.Name or tostring(key or "Alt")
	return self.ToggleKey
end

function WindowMethods:GetToggleKey()
	return self.ToggleKey
end
WindowMethods.GetToggleKeyDisplayName = WindowMethods.GetToggleKey

function WindowMethods:OpenHelp(raw, title, kind)
	local help = Help(raw, title, kind)
	if not help then return false end
	if not self.HelpOverlay then
		local overlay = Button(Orion, "OrionGuideOverlay", "", UDim2.fromScale(1, 1))
		overlay.BackgroundColor3, overlay.BackgroundTransparency, overlay.ZIndex = Color3.fromRGB(8, 10, 12), 0.4, 100
		local sheet = Frame(overlay, "GuideSheet", UDim2.new(0.8, 0, 0.75, 0), UDim2.fromScale(0.5, 0.5), "Main", 12)
		sheet.AnchorPoint = Vector2.new(0.5, 0.5)
		New("UISizeConstraint", sheet, {MaxSize = Vector2.new(560, 480)})
		Stroke(sheet)
		self.HelpTitle = Text(sheet, "Title", "", UDim2.new(1, -68, 0, 48), UDim2.fromOffset(18, 0), 16, "Text", true)
		local close = Round(Button(sheet, "Close", "×", UDim2.fromOffset(28, 28), UDim2.new(1, -40, 0, 10), "Divider"), 7)
		Frame(sheet, "Divider", UDim2.new(1, 0, 0, 1), UDim2.fromOffset(0, 47), "Stroke")
		local scroll = Scroll(sheet, "GuideContent", UDim2.new(1, -24, 1, -60), UDim2.fromOffset(12, 52), 6)
		self.HelpBody = Text(scroll, "Body", "", UDim2.new(1, -8, 0, 20), nil, 13, "TextDark")
		self.HelpBody.AutomaticSize, self.HelpBody.TextWrapped = Enum.AutomaticSize.Y, true
		self.HelpBody.TextTruncate = Enum.TextTruncate.None
		Connect(self, close.Activated, function() self:CloseHelp() end)
		Connect(self, overlay.Activated, function() self:CloseHelp() end)
		self.HelpOverlay, self.HelpScroll = overlay, scroll
	end
	local lines = {help.Content}
	for index, step in ipairs(help.Steps) do table.insert(lines, tostring(index) .. ". " .. tostring(step)) end
	if help.Warning ~= "" then table.insert(lines, "\n" .. (Language.Help_WarningPrefix or "Note: ") .. help.Warning) end
	self.HelpTitle.Text, self.HelpBody.Text = help.Title, table.concat(lines, "\n\n")
	self.HelpScroll.CanvasPosition = Vector2.zero
	self.HelpOverlay.Visible = true
	return true
end

function WindowMethods:CloseHelp()
	if self.HelpOverlay then self.HelpOverlay.Visible = false end
	return true
end

function WindowMethods:GetHelpEntries()
	local entries = {}
	for _, tab in ipairs(self.Tabs) do
		for _, control in ipairs(tab.Controls) do
			if control.Help then
				table.insert(entries, {Title = control.Name, Type = control.Kind,
					GetHelp = function() return control:GetHelp() end,
					Open = function() return control:OpenHelp() end})
			end
		end
	end
	return entries
end

function OrionLib:MakeWindow(config)
	assert(self:IsRunning(), "Cannot create a window after Destroy")
	config = config or {}
	local settings = config.BuiltInSettings
	settings = type(settings) == "table" and settings or {Enabled = settings == true}
	if settings.Enabled == nil then settings.Enabled = true end
	local folder = tostring(config.ConfigFolder or "WUKONG Hub"):gsub("[\\/]+$", "")
	local filename = tostring(settings.FileName or "OrionUI.json"):gsub("[^%w%._%-]", "_")
	local preferences = Copy(DefaultPreferences)
	preferences.Appearance.Scale = tonumber(config.Scale) or 1
	Merge(preferences.Dock, config.DockLayout or config.DockBar)
	if type(settings.Legacy) == "table" then
		local legacy = settings.Legacy
		preferences.Appearance.Scale = tonumber(legacy.menuScale) or preferences.Appearance.Scale
		preferences.Status.Enabled = legacy.fpsbut ~= false
		preferences.Status.Scale = math.clamp((tonumber(legacy.statusWidgetScale) or 100) / 100, 0.7, 1.4)
		preferences.Status.OffsetX = tonumber(legacy.statusWidgetXOffset) or 0
		preferences.Status.Collapsed = legacy.statusWidgetCollapsed == true
	end
	Merge(preferences, settings.Preferences)
	local stored = settings.Enabled and settings.Save ~= false and ReadJson(folder .. "/" .. filename)
	if stored then preferences = Merge(preferences, MigratePreferences(stored)) end
	local window = setmetatable({
		Config = config, Settings = settings, Preferences = preferences, Folder = folder, PreferencePath = folder .. "/" .. filename,
		Name = tostring(config.Name or config.Title or "Wukong HUD"), Tabs = {}, Connections = {}, TouchCount = 0,
		PendingInitializers = {}, CacheLimit = math.max(1, math.floor(tonumber(config.TabCacheLimit) or 2)),
		Query = "", SearchRevision = 0, Minimized = false, Visible = config.StartHidden ~= true,
		ToggleX = 18, ToggleY = 110, Chips = {}
	}, WindowMethods)
	window.Window = window
	table.insert(Windows, window)
	self.Folder, self.SaveCfg = folder, config.SaveConfig == true
	window:SetToggleKey(config.ToggleKey or "Alt")

	-- Window shell: the darkest surface (Rail) shared by the title bar and the sidebar.
	-- The page sits on a lighter inset panel whose corners stay inside the shell, so nothing needs masking.
	local main = Frame(Orion, "MainWindow", UDim2.fromOffset(760, 470), nil, "Rail", 12)
	main.ClipsDescendants, main.ZIndex = true, 10
	window.Backdrop = Round(New("ImageLabel", main, {
		Name = "Backdrop", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Image = "",
		ScaleType = Enum.ScaleType.Crop, Visible = false, ZIndex = 0
	}), 12)
	window.Panel = Frame(main, "ContentPanel", UDim2.new(1, -208, 1, -TOP_BAR - 8), UDim2.fromOffset(200, TOP_BAR), "Main", 10)
	window.Panel.ZIndex = 1
	Stroke(window.Panel).Transparency = 0.35
	-- Edge: accent along the top fading into the normal stroke (a static gradient, no animation).
	local edge = New("UIStroke", main, {Thickness = 1, Color = Color3.new(1, 1, 1), ApplyStrokeMode = Enum.ApplyStrokeMode.Border})
	window.EdgeGradient = New("UIGradient", edge, {Rotation = 90})
	window.Main = main
	window.ScaleObject = New("UIScale", main, {Scale = 1})

	local top = Frame(main, "TopBar", UDim2.new(1, 0, 0, TOP_BAR))
	top.ZIndex = 3
	local titleRow = Frame(top, "TitleRow", UDim2.new(1, -96, 1, 0), UDim2.fromOffset(16, 0))
	titleRow.ClipsDescendants = true
	New("UIListLayout", titleRow, {FillDirection = Enum.FillDirection.Horizontal, VerticalAlignment = Enum.VerticalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8)})
	window.TitleRow = titleRow
	window.Logo = New("TextLabel", titleRow, {
		Name = "Logo", Size = UDim2.fromOffset(24, 24), LayoutOrder = 0, BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold, TextSize = 20, RichText = false, Text = ""
	})
	window.Title = Text(titleRow, "Title", "", UDim2.fromOffset(0, 20), nil, 15, "Text", true)
	window.Title.AutomaticSize, window.Title.TextTruncate, window.Title.LayoutOrder = Enum.AutomaticSize.X, Enum.TextTruncate.None, 1
	SetWindowTitle(window, window.Name)
	for index, definition in ipairs({{"Minimize", "rbxassetid://7072719338"}, {"Close", "rbxassetid://7072725342"}}) do
		local button = Round(Button(top, definition[1], "", UDim2.fromOffset(28, 28), UDim2.new(1, -72 + (index - 1) * 32, 0, 8), "Divider"), 7)
		button.BackgroundTransparency = 1
		Paint(New("ImageLabel", button, {Name = "Ico", BackgroundTransparency = 1, Image = definition[2], Size = UDim2.fromOffset(16, 16), Position = UDim2.fromOffset(6, 6)}), "ImageColor3", "TextDark")
		Hover(window, button, function(inside) button.BackgroundTransparency = inside and 0 or 1 end)
		Connect(window, button.Activated, function()
			if definition[1] == "Close" then
				window:SetMenuVisible(false)
				if type(config.CloseCallback) == "function" then pcall(config.CloseCallback) end
			else
				window.Minimized = not window.Minimized
				LayoutWindow(window)
			end
		end)
	end
	local drag = Frame(main, "DragPoint", UDim2.new(1, -84, 0, TOP_BAR))
	drag.Active, drag.ZIndex = true, 4
	Pointer(window, drag, function(pointer)
		pointer.Start = Vector2.new(main.Position.X.Offset, main.Position.Y.Offset)
	end, function(pointer, position)
		local delta = position - pointer.Origin
		if delta.Magnitude < 5 then return end
		window.Position = ClampPosition(pointer.Start + Vector2.new(delta.X, delta.Y), main.AbsoluteSize)
		main.Position = UDim2.fromOffset(window.Position.X, window.Position.Y)
	end)

	-- Sidebar: search, tab list with one shared accent indicator, player footer.
	window.Drawer = Frame(main, "Drawer", UDim2.new(0, 200, 1, -TOP_BAR), UDim2.fromOffset(0, TOP_BAR))
	window.Drawer.ZIndex = 2
	local searchPod = Frame(window.Drawer, "SearchPod", UDim2.new(1, -20, 0, 30), UDim2.fromOffset(10, 10), "Divider", 8)
	window.SearchInput = InputBox(searchPod, "Search", UDim2.new(1, -26, 1, 0), UDim2.new())
	window.SearchInput.BackgroundTransparency = 1
	window.SearchInput.PlaceholderText = config.SearchPlaceholder or "Search all tabs..."
	window.SearchClear = Button(searchPod, "Clear", "×", UDim2.fromOffset(24, 30), UDim2.new(1, -26, 0, 0))
	Paint(window.SearchClear, "TextColor3", "TextDark")
	window.SearchClear.Visible = false
	window.TabHolder = Scroll(window.Drawer, "TabList", UDim2.new(1, 0, 1, -100), UDim2.fromOffset(0, 48), nil, 2)
	window.TabHolder.ScrollBarThickness = 2
	Pad(window.TabHolder, 2, 10, 4, 10)
	window.Indicator = Frame(window.TabHolder, "Indicator", UDim2.fromOffset(3, 16), UDim2.new(0, 0, 0.5, 0), "Accent", 2)
	window.Indicator.AnchorPoint, window.Indicator.Visible = Vector2.new(0, 0.5), false
	local footer = Frame(window.Drawer, "Footer", UDim2.new(1, 0, 0, 52), UDim2.new(0, 0, 1, -52))
	Frame(footer, "Line", UDim2.new(1, -20, 0, 1), UDim2.fromOffset(10, 0), "Stroke")
	local player = Players.LocalPlayer
	local avatar = Round(New("ImageLabel", footer, {
		Name = "Avatar", Size = UDim2.fromOffset(30, 30), Position = UDim2.fromOffset(12, 11), ScaleType = Enum.ScaleType.Crop,
		Image = player and ("rbxthumb://type=AvatarHeadShot&id=" .. tostring(player.UserId) .. "&w=48&h=48") or ""
	}), 15)
	Paint(avatar, "BackgroundColor3", "Divider")
	local user = Text(footer, "User", player and player.DisplayName or "Wukong", UDim2.new(1, -62, 0, 16), UDim2.fromOffset(50, 10), 12, "Text", true)
	user.RichText = false
	window.SearchHint = Text(footer, "Caption", "WUKONG HUD", UDim2.new(1, -62, 0, 14), UDim2.fromOffset(50, 27), 10, "Accent", true)
	if config.SearchEnabled == false then
		searchPod.Visible = false
		window.TabHolder.Position, window.TabHolder.Size = UDim2.fromOffset(0, 8), UDim2.new(1, 0, 1, -60)
	end
	Connect(window, window.SearchInput:GetPropertyChangedSignal("Text"), function()
		window.Query = window.SearchInput.Text
		QueueSearch(window)
	end)
	Connect(window, window.SearchClear.Activated, function() window.SearchInput.Text = "" end)

	-- Page area: the active tab's name, then its cards.
	window.PageTitle = Text(main, "PageTitle", "", UDim2.new(1, -236, 0, 20), UDim2.fromOffset(218, TOP_BAR + 9), 16, "Text", true)
	window.PageSub = Text(main, "PageSubtitle", "", UDim2.new(1, -236, 0, 14), UDim2.fromOffset(218, TOP_BAR + 30), 11, "TextDark")
	window.PageSub.RichText = false
	window.PageTitle.ZIndex, window.PageSub.ZIndex = 2, 2
	window.Content = Frame(main, "PanelContentShell", UDim2.new(1, -208, 1, -TOP_BAR - PAGE_HEADER - 8), UDim2.fromOffset(200, TOP_BAR + PAGE_HEADER))

	-- Floating toggle, same as the live lib: rainbow frame while visible, artwork changes every 10 s.
	window.Toggle = Round(New("TextButton", Orion, {
		Name = "ClassicToggleButton", Size = UDim2.fromOffset(TOGGLE_SIZE, TOGGLE_SIZE), AutoButtonColor = false,
		Text = "", Active = true, BackgroundColor3 = Color3.fromRGB(255, 182, 193), ZIndex = 20
	}), 12)
	local toggleImages = {104565360961746, 97222033961054, 100666127016462, 99523510087918, 76073539956778, 113365556305806, 83770235873350}
	local imageIndex, imageChangedAt = 1, os.clock()
	window.ToggleIcon = Round(New("ImageLabel", window.Toggle, {
		Name = "Icon", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
		Image = "rbxassetid://" .. toggleImages[imageIndex], ScaleType = Enum.ScaleType.Fit, ZIndex = 21
	}), 12)
	local toggleStroke = New("UIStroke", window.ToggleIcon, {Color = Color3.fromRGB(255, 105, 180), Thickness = 2})
	window:SetDockLayoutConfig(config.DockLayout or config.DockBar or {})
	window.ToggleAnimation = task.spawn(function()
		while not OrionLib.Destroyed and window.Toggle.Parent do
			local now = os.clock()
			if now - imageChangedAt >= 10 then
				imageIndex = (imageIndex + math.random(1, #toggleImages - 1) - 1) % #toggleImages + 1
				window.ToggleIcon.Image = "rbxassetid://" .. toggleImages[imageIndex]
				imageChangedAt = now
			end
			if window.Toggle.Visible and Orion.Enabled then
				local hue = (now % 1.92) / 1.92
				window.Toggle.BackgroundColor3 = Color3.fromHSV(hue, 0.5, 0.8)
				toggleStroke.Color = Color3.fromHSV(hue, 1, 1)
				task.wait(0.05)
			else
				task.wait(0.5)
			end
		end
	end)
	local suppressUntil = 0
	Pointer(window, window.Toggle, function(pointer)
		pointer.Start = Vector2.new(window.ToggleX, window.ToggleY)
	end, function(pointer, position)
		local delta = position - pointer.Origin
		if delta.Magnitude > 6 then pointer.Dragged = true end
		if pointer.Dragged then
			window.ToggleX, window.ToggleY = pointer.Start.X + delta.X, pointer.Start.Y + delta.Y
			LayoutToggle(window)
		end
	end, function(pointer)
		if pointer.Dragged then
			suppressUntil = os.clock() + 0.2
			if window.OnToggleMoved then pcall(window.OnToggleMoved, window.ToggleX, window.ToggleY) end
		end
	end)
	Connect(window, window.Toggle.Activated, function()
		if os.clock() >= suppressUntil and not (ActivePointer and ActivePointer.Dragged) then window:ToggleMenu() end
	end)
	local function bindViewport()
		if window.ViewportConnection then window.ViewportConnection:Disconnect() end
		if workspace.CurrentCamera then
			window.ViewportConnection = Connect(window, workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"), function() LayoutWindow(window) end)
		end
		LayoutWindow(window)
	end
	Connect(window, workspace:GetPropertyChangedSignal("CurrentCamera"), bindViewport)
	Connect(window, Input.InputBegan, function(input, processed)
		if Input:GetFocusedTextBox() then return end
		local key = input.KeyCode.Name
		local match = key == window.ToggleKey or (window.ToggleKey == "Alt" and (key == "LeftAlt" or key == "RightAlt"))
		if match then window:ToggleMenu()
		elseif not processed and key == "Escape" then window:CloseHelp()
		elseif key == "F" and (Input:IsKeyDown(Enum.KeyCode.LeftControl) or Input:IsKeyDown(Enum.KeyCode.RightControl)) and config.SearchEnabled ~= false then
			window:SetMenuVisible(true)
			window.Minimized = false
			LayoutWindow(window)
			window.SearchInput:CaptureFocus()
		end
	end)
	ApplyPreferences(window)
	bindViewport()
	window:SetMenuVisible(config.StartHidden ~= true)
	if stored and (tonumber(stored.Schema) or 0) < DefaultPreferences.Schema then SavePreferences(window) end
	if settings.Enabled and settings.AutoCreate == true then window:AddBuiltInSettings() end
	return window
end

function WindowMethods:AddBuiltInSettings(config)
	if self.SettingsTab then return self.SettingsTab end
	config = config or {}
	local tab = self:MakeTab({Name = config.Name or Language.TabName_UISettings or "UI Settings"})
	local appearance = tab:AddSection({Name = Language.Section_UIAppearance or "Appearance"})
	appearance:AddSlider({Name = "Menu Scale", Min = 0.7, Max = 1.35, Increment = 0.05, Default = self:GetScale(),
		Callback = function(value) self:SetScale(value) end})
	for _, item in ipairs({{"Notifications.Enabled", "Enable notifications"}, {"Status.Enabled", "Show FPS/Ping"}}) do
		tab:AddToggle({Name = item[2], Default = self:GetUiPreference(item[1]),
			Callback = function(value) self:SetUiPreference(item[1], value) end})
	end
	tab:AddButton({Name = "Restore UI defaults", Callback = function() self:ResetUiPreferences() end})
	self.SettingsTab = tab
	return tab
end

function WindowMethods:SetMotionConfig(config, skipSave)
	config = config or {}
	local reduced = config.Reduced
	if config.Mode then reduced = config.Mode == "reduced" or config.Mode == "off" end
	if reduced ~= nil then self:SetUiPreference("Appearance.ReduceMotion", reduced == true, skipSave) end
	return Copy(OrionLib.MotionConfig)
end

function OrionLib:RegisterIcon(name, asset)
	if type(name) ~= "string" or type(asset) ~= "string" then return false end
	Icons[name] = asset
	return true
end

function OrionLib:RegisterIcons(icons)
	local count = 0
	for name, asset in pairs(type(icons) == "table" and icons or {}) do
		if self:RegisterIcon(name, asset) then count += 1 end
	end
	return count
end

function OrionLib:RegisterTheme(name, colors)
	if type(name) ~= "string" or type(colors) ~= "table" then return false end
	self.Themes[name] = Merge(Copy(Palette), colors)
	if not table.find(ThemeOrder, name) then table.insert(ThemeOrder, name) end
	return true
end

function OrionLib:GetThemes()
	return table.clone(ThemeOrder)
end

function OrionLib:SetTheme(name)
	if not self.Themes[name] then return false end
	for _, window in ipairs(Windows) do window:SetTheme(name) end
	if #Windows == 0 then
		self.SelectedTheme, Theme = name, Copy(self.Themes[name])
		RefreshTheme()
	end
	return true
end

function OrionLib:GetTheme()
	return Copy(Theme)
end

-- The hub supplies its notification/status renderer; never create a duplicate HUD.
function OrionLib:MakeNotification(config)
	local notifier = Environment.WK_LEGACY_NOTIFIER
	if notifier and type(notifier.New) == "function" then
		config = config or {}
		return notifier.New(config.Content or config.Text or config.Name or "", config.Time or config.Duration)
	end
	return nil
end
OrionLib.MakeNotifi = OrionLib.MakeNotification

function OrionLib:New(message, duration, options)
	local config = Copy(options or {})
	config.Content, config.Time = tostring(message or ""), duration
	return self:MakeNotification(config)
end

function OrionLib:GetNotifier(defaults)
	return {New = function(message, duration, options)
		local merged = Copy(defaults or {})
		for key, value in pairs(options or {}) do merged[key] = value end
		return self:New(message, duration, merged)
	end}
end

function OrionLib:CreateStatusWidget()
	return nil
end

function WindowMethods:GetNotifier(defaults)
	return OrionLib:GetNotifier(defaults)
end

function WindowMethods:MakeNotification(config)
	if self.Preferences.Notifications.Enabled then return OrionLib:MakeNotification(config) end
	return nil
end

function WindowMethods:CreateStatusWidget(config)
	return OrionLib:CreateStatusWidget(config)
end

local function ConfigPath(name)
	return tostring(OrionLib.Folder or "OrionLib") .. "/" .. tostring(name or game.GameId):gsub("[<>:\"/\\|%?%*]", "_") .. ".txt"
end

SaveFlags = function(name)
	if not OrionLib.SaveCfg then return false end
	local data = {}
	for name, flag in pairs(OrionLib.Flags) do if flag.Save then data[name] = Copy(flag.Value) end end
	return WriteJson(OrionLib.Folder, ConfigPath(name), data)
end

function OrionLib:SaveConfig(name)
	return SaveFlags(name)
end

function OrionLib:LoadConfig(name)
	local values = ReadJson(ConfigPath(name))
	if not values then return false end
	for key, value in pairs(values) do if self.Flags[key] then self.Flags[key]:Set(value) end end
	return true
end

function OrionLib:Init()
	if self.SaveCfg then self:LoadConfig() end
	for _, window in ipairs(Windows) do SearchWindow(window) end
	return true
end

function OrionLib:Destroy()
	if self.Destroyed then return end
	self.Destroyed = true
	if ActivePointer then ActivePointer.Stop() end
	for _, window in ipairs(Windows) do
		if window.ToggleAnimation then pcall(task.cancel, window.ToggleAnimation) end
		if window.SavePending then SavePreferences(window) end
		for _, tab in ipairs(window.Tabs) do UnmountTab(tab) end
	end
	for _, connection in ipairs(self.Connections) do connection:Disconnect() end
	table.clear(self.Connections)
	table.clear(self.Flags)
	table.clear(self.ThemeObjects)
	table.clear(Windows)
	Orion:Destroy()
end

return OrionLib
