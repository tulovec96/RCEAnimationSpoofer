--!strict
-- RCE Animation Migrator
-- ------------------------------------------------------------------
-- Recursively publishes KeyframeSequences from:
--     ReplicatedFirst["Animations To Reupload"]
-- and rewires matching Animation.AnimationId values under:
--     ReplicatedStorage.RCE_Engine.Animations
--
-- Publishes with an adaptive concurrent worker pool, retry + backoff on
-- failures, cancel support, and a "retry failed only" pass.
--
-- First-party dev tool: only touches instances inside YOUR OWN open place.
-- Requires the "CreateAssetAsync" Studio beta feature. See README.md.
-- ------------------------------------------------------------------

local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local AssetService = game:GetService("AssetService")

local SOURCE_PATH = { "Animations To Reupload" } -- relative to ReplicatedFirst
local DEST_PATH = { "RCE_Engine", "Animations" }  -- relative to ReplicatedStorage

local RETRY_BASE_DELAY = 1 -- seconds; exponential backoff between retries (1s, 2s, 4s, ... capped)
local RETRY_MAX_DELAY = 30 -- seconds; backoff never waits longer than this between attempts

-- No concurrency limit: every animation is published in parallel at once.
-- Uploads that fail simply retry with backoff until they succeed (see
-- publishUntilSuccess below), so there's no throughput to "tune" -- this is
-- just maximum parallelism.


----------------------------------------------------------------------
-- Theme
----------------------------------------------------------------------

local COLOR_BG = Color3.fromRGB(44, 44, 44)
local COLOR_PANEL = Color3.fromRGB(55, 55, 55)
local COLOR_PANEL_ALT = Color3.fromRGB(50, 50, 50)
local COLOR_BORDER = Color3.fromRGB(70, 70, 70)
local COLOR_TEXT = Color3.fromRGB(232, 232, 232)
local COLOR_SUBTEXT = Color3.fromRGB(160, 160, 160)
local COLOR_ACCENT = Color3.fromRGB(0, 162, 255)
local COLOR_ACCENT_DIM = Color3.fromRGB(0, 110, 175)
local COLOR_SUCCESS = Color3.fromRGB(90, 200, 110)
local COLOR_ERROR = Color3.fromRGB(235, 90, 90)
local COLOR_ERROR_DIM = Color3.fromRGB(120, 60, 60)
local COLOR_WARN = Color3.fromRGB(235, 180, 70)

----------------------------------------------------------------------
-- Toolbar / dock widget setup
----------------------------------------------------------------------

local toolbar = plugin:CreateToolbar("RCE Animation Migrator")
local toggleButton = toolbar:CreateButton(
	"Animation Migrator",
	"Open the RCE Animation Migrator panel",
	"rbxassetid://4458901886" -- placeholder icon, swap for your own asset
)
toggleButton.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Float,
	false,
	false,
	560, -- default width (bigger)
	760, -- default height (bigger)
	440, -- min width
	520 -- min height
)

local widget = plugin:CreateDockWidgetPluginGui("RCEAnimationMigratorWidget", widgetInfo)
widget.Title = "RCE Animation Migrator"

toggleButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleButton:SetActive(widget.Enabled)
end)

----------------------------------------------------------------------
-- UI construction helpers
----------------------------------------------------------------------

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
	return c
end

local function stroke(parent: Instance, color: Color3, thickness: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness or 1
	s.Parent = parent
	return s
end

local function makeLabel(parent: Instance, text: string, size: UDim2, opts: { [string]: any }?)
	opts = opts or {}
	local label = Instance.new("TextLabel")
	label.Text = text
	label.Size = size
	label.BackgroundTransparency = 1
	label.Font = opts.Bold and Enum.Font.GothamBold or Enum.Font.Gotham
	label.TextSize = opts.TextSize or 14
	label.TextColor3 = opts.Color or COLOR_TEXT
	label.TextXAlignment = opts.Align or Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.TextWrapped = opts.Wrapped or false
	label.Parent = parent
	return label
end

local function makeButton(parent: Instance, text: string, size: UDim2, bg: Color3)
	local btn = Instance.new("TextButton")
	btn.Text = text
	btn.Size = size
	btn.BackgroundColor3 = bg
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 13
	btn.TextColor3 = Color3.new(1, 1, 1)
	btn.AutoButtonColor = true
	btn.Parent = parent
	corner(btn, 6)
	return btn
end

local function makeTextBox(parent: Instance, placeholder: string, defaultText: string)
	local box = Instance.new("TextBox")
	box.Size = UDim2.new(1, 0, 0, 26)
	box.PlaceholderText = placeholder
	box.Text = defaultText
	box.ClearTextOnFocus = false
	box.BackgroundColor3 = COLOR_BG
	box.TextColor3 = COLOR_TEXT
	box.PlaceholderColor3 = COLOR_SUBTEXT
	box.Font = Enum.Font.Gotham
	box.TextSize = 13
	box.Parent = parent
	corner(box, 4)
	stroke(box, COLOR_BORDER)
	return box
end

----------------------------------------------------------------------
-- Root layout
----------------------------------------------------------------------

local root = Instance.new("Frame")
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = COLOR_BG
root.BorderSizePixel = 0
root.Parent = widget

local rootPadding = Instance.new("UIPadding")
rootPadding.PaddingTop = UDim.new(0, 20)
rootPadding.PaddingBottom = UDim.new(0, 16)
rootPadding.PaddingLeft = UDim.new(0, 20)
rootPadding.PaddingRight = UDim.new(0, 20)
rootPadding.Parent = root

local rootLayout = Instance.new("UIListLayout")
rootLayout.FillDirection = Enum.FillDirection.Vertical
rootLayout.SortOrder = Enum.SortOrder.LayoutOrder
rootLayout.Padding = UDim.new(0, 12)
rootLayout.Parent = root

local topSection = Instance.new("Frame")
topSection.Size = UDim2.new(1, 0, 0, 0)
topSection.AutomaticSize = Enum.AutomaticSize.Y
topSection.BackgroundTransparency = 1
topSection.LayoutOrder = 1
topSection.Parent = root

local topLayout = Instance.new("UIListLayout")
topLayout.FillDirection = Enum.FillDirection.Vertical
topLayout.SortOrder = Enum.SortOrder.LayoutOrder
topLayout.Padding = UDim.new(0, 12)
topLayout.Parent = topSection

-- Header ----------------------------------------------------------------

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 38)
header.BackgroundTransparency = 1
header.LayoutOrder = 1
header.Parent = topSection

makeLabel(header, "RCE Animation Migrator", UDim2.new(1, -34, 0, 22), { Bold = true, TextSize = 18 })
local pathsLabel = makeLabel(
	header,
	("ReplicatedFirst/%s -> ReplicatedStorage/%s"):format(table.concat(SOURCE_PATH, "/"), table.concat(DEST_PATH, "/")),
	UDim2.new(1, -34, 0, 16),
	{ TextSize = 11, Color = COLOR_SUBTEXT }
)
pathsLabel.Position = UDim2.new(0, 0, 0, 22)
pathsLabel.TextWrapped = true

local guideToggleButton = Instance.new("TextButton")
guideToggleButton.Text = "?"
guideToggleButton.Size = UDim2.new(0, 26, 0, 26)
guideToggleButton.Position = UDim2.new(1, -26, 0, 0)
guideToggleButton.BackgroundColor3 = COLOR_PANEL
guideToggleButton.Font = Enum.Font.GothamBold
guideToggleButton.TextSize = 15
guideToggleButton.TextColor3 = COLOR_ACCENT
guideToggleButton.AutoButtonColor = true
guideToggleButton.Parent = header
corner(guideToggleButton, 13)
stroke(guideToggleButton, COLOR_BORDER)

-- Guide panel -------------------------------------------------------------
-- Shown automatically the first time this plugin runs (remembered via
-- plugin settings), and re-openable anytime via the "?" button, since most
-- people won't read a README before clicking buttons.

local guidePanel = Instance.new("Frame")
guidePanel.Size = UDim2.new(1, 0, 0, 0)
guidePanel.AutomaticSize = Enum.AutomaticSize.Y
guidePanel.BackgroundColor3 = COLOR_PANEL_ALT
guidePanel.LayoutOrder = 2
guidePanel.Visible = false
guidePanel.Parent = topSection
corner(guidePanel, 8)
stroke(guidePanel, COLOR_ACCENT_DIM)

local guidePad = Instance.new("UIPadding")
guidePad.PaddingTop = UDim.new(0, 12)
guidePad.PaddingBottom = UDim.new(0, 12)
guidePad.PaddingLeft = UDim.new(0, 14)
guidePad.PaddingRight = UDim.new(0, 14)
guidePad.Parent = guidePanel

local guideLayout = Instance.new("UIListLayout")
guideLayout.SortOrder = Enum.SortOrder.LayoutOrder
guideLayout.Padding = UDim.new(0, 6)
guideLayout.Parent = guidePanel

local guideHeaderRow = Instance.new("Frame")
guideHeaderRow.Size = UDim2.new(1, 0, 0, 20)
guideHeaderRow.BackgroundTransparency = 1
guideHeaderRow.LayoutOrder = 1
guideHeaderRow.Parent = guidePanel
makeLabel(guideHeaderRow, "Quick Guide", UDim2.new(1, -20, 1, 0), { Bold = true, TextSize = 14, Color = COLOR_ACCENT })

local guideCloseButton = Instance.new("TextButton")
guideCloseButton.Text = "x"
guideCloseButton.Size = UDim2.new(0, 20, 0, 20)
guideCloseButton.Position = UDim2.new(1, -20, 0, 0)
guideCloseButton.BackgroundTransparency = 1
guideCloseButton.Font = Enum.Font.GothamBold
guideCloseButton.TextSize = 16
guideCloseButton.TextColor3 = COLOR_SUBTEXT
guideCloseButton.Parent = guideHeaderRow

local guideBody = makeLabel(
	guidePanel,
	table.concat({
		"1. One-time setup: File -> Beta Features -> enable \"CreateAssetAsync\" -> restart Studio.",
		"2. Reopen this place after restarting.",
		"3. (Optional) Home tab -> Game Settings -> Security -> Allow HTTP Requests.",
		"4. Pick \"Upload to\": My Account (default) or Group.",
		"5. Click Scan to list every animation that will be migrated. Nothing uploads yet.",
		"6. Review the list, then click Migrate. Watch the stats bar and log as it runs.",
		"7. Cancel stops a run safely. Anything still mid-retry becomes \"Resume Unfinished\".",
		"8. Uploads that fail just keep retrying automatically (with backoff) until they succeed --",
		"   nothing is ever abandoned unless you cancel while it's still retrying.",
	}, "\n"),
	UDim2.new(1, 0, 0, 0),
	{ TextSize = 12, Color = COLOR_TEXT, Wrapped = true }
)
guideBody.LayoutOrder = 2
guideBody.AutomaticSize = Enum.AutomaticSize.Y
guideBody.TextYAlignment = Enum.TextYAlignment.Top

local guideFooterLabel = makeLabel(
	guidePanel,
	"Full details (troubleshooting, how the plugin works) are in this project's README.md.",
	UDim2.new(1, 0, 0, 0),
	{ TextSize = 11, Color = COLOR_SUBTEXT, Wrapped = true }
)
guideFooterLabel.LayoutOrder = 3
guideFooterLabel.AutomaticSize = Enum.AutomaticSize.Y

local function setGuideVisible(visible: boolean)
	guidePanel.Visible = visible
end

guideToggleButton.MouseButton1Click:Connect(function()
	setGuideVisible(not guidePanel.Visible)
end)
guideCloseButton.MouseButton1Click:Connect(function()
	setGuideVisible(false)
end)

do
	local ok, hasSeenGuide = pcall(function()
		return plugin:GetSetting("RCEAnimationMigrator_GuideSeen")
	end)
	if not ok or not hasSeenGuide then
		setGuideVisible(true)
		pcall(function()
			plugin:SetSetting("RCEAnimationMigrator_GuideSeen", true)
		end)
	end
end

-- Config panel ------------------------------------------------------------

local configPanel = Instance.new("Frame")
configPanel.Size = UDim2.new(1, 0, 0, 0)
configPanel.AutomaticSize = Enum.AutomaticSize.Y
configPanel.BackgroundColor3 = COLOR_PANEL
configPanel.LayoutOrder = 3
configPanel.Parent = topSection
corner(configPanel, 8)
stroke(configPanel, COLOR_BORDER)

local configPad = Instance.new("UIPadding")
configPad.PaddingTop = UDim.new(0, 12)
configPad.PaddingBottom = UDim.new(0, 12)
configPad.PaddingLeft = UDim.new(0, 14)
configPad.PaddingRight = UDim.new(0, 14)
configPad.Parent = configPanel

local configLayout = Instance.new("UIListLayout")
configLayout.SortOrder = Enum.SortOrder.LayoutOrder
configLayout.Padding = UDim.new(0, 10)
configLayout.Parent = configPanel

-- Row 1: Upload target segmented control (User / Group), default User
local targetRow = Instance.new("Frame")
targetRow.Size = UDim2.new(1, 0, 0, 42)
targetRow.BackgroundTransparency = 1
targetRow.LayoutOrder = 1
targetRow.Parent = configPanel
makeLabel(targetRow, "Upload to:", UDim2.new(1, 0, 0, 16), { TextSize = 12, Color = COLOR_SUBTEXT })

local segmentHolder = Instance.new("Frame")
segmentHolder.Position = UDim2.new(0, 0, 0, 18)
segmentHolder.Size = UDim2.new(1, 0, 0, 26)
segmentHolder.BackgroundColor3 = COLOR_BG
segmentHolder.Parent = targetRow
corner(segmentHolder, 6)
stroke(segmentHolder, COLOR_BORDER)

local segmentLayout = Instance.new("UIListLayout")
segmentLayout.FillDirection = Enum.FillDirection.Horizontal
segmentLayout.Padding = UDim.new(0, 0)
segmentLayout.Parent = segmentHolder

local userTargetButton = makeButton(segmentHolder, "My Account (User)", UDim2.new(0.5, 0, 1, 0), COLOR_ACCENT)
userTargetButton.AutoButtonColor = false
local groupTargetButton = makeButton(segmentHolder, "Group", UDim2.new(0.5, 0, 1, 0), COLOR_BG)
groupTargetButton.AutoButtonColor = false
groupTargetButton.TextColor3 = COLOR_SUBTEXT

-- Row 2: Group ID (only visible when Group is selected)
local groupRow = Instance.new("Frame")
groupRow.Size = UDim2.new(1, 0, 0, 42)
groupRow.BackgroundTransparency = 1
groupRow.LayoutOrder = 2
groupRow.Visible = false
groupRow.Parent = configPanel
makeLabel(groupRow, "Group ID:", UDim2.new(1, 0, 0, 16), { TextSize = 12, Color = COLOR_SUBTEXT })
local groupIdBox = makeTextBox(groupRow, "e.g. 1234567", "")
groupIdBox.Position = UDim2.new(0, 0, 0, 18)

local uploadTargetIsGroup = false

local function refreshTargetButtons()
	userTargetButton.BackgroundColor3 = uploadTargetIsGroup and COLOR_BG or COLOR_ACCENT
	userTargetButton.TextColor3 = uploadTargetIsGroup and COLOR_SUBTEXT or Color3.new(1, 1, 1)
	groupTargetButton.BackgroundColor3 = uploadTargetIsGroup and COLOR_ACCENT or COLOR_BG
	groupTargetButton.TextColor3 = uploadTargetIsGroup and Color3.new(1, 1, 1) or COLOR_SUBTEXT
	groupRow.Visible = uploadTargetIsGroup
end

userTargetButton.MouseButton1Click:Connect(function()
	uploadTargetIsGroup = false
	refreshTargetButtons()
end)
groupTargetButton.MouseButton1Click:Connect(function()
	uploadTargetIsGroup = true
	refreshTargetButtons()
end)
refreshTargetButtons()

-- Row 3: informational only -- concurrency is unlimited, all animations
-- upload in parallel simultaneously. No fields needed here.
local speedInfoRow = Instance.new("Frame")
speedInfoRow.Size = UDim2.new(1, 0, 0, 16)
speedInfoRow.BackgroundTransparency = 1
speedInfoRow.LayoutOrder = 3
speedInfoRow.Parent = configPanel
makeLabel(
	speedInfoRow,
	"Upload speed: maximum -- every animation publishes in parallel at once.",
	UDim2.new(1, 0, 1, 0),
	{ TextSize = 12, Color = COLOR_SUBTEXT }
)

-- Action buttons ------------------------------------------------------------

local actionsRow = Instance.new("Frame")
actionsRow.Size = UDim2.new(1, 0, 0, 36)
actionsRow.BackgroundTransparency = 1
actionsRow.LayoutOrder = 4
actionsRow.Parent = topSection

local actionsLayout = Instance.new("UIListLayout")
actionsLayout.FillDirection = Enum.FillDirection.Horizontal
actionsLayout.Padding = UDim.new(0, 8)
actionsLayout.Parent = actionsRow

local scanButton = makeButton(actionsRow, "Scan", UDim2.new(0, 90, 1, 0), COLOR_PANEL)
stroke(scanButton, COLOR_BORDER)
local migrateButton = makeButton(actionsRow, "Migrate", UDim2.new(0, 140, 1, 0), COLOR_ACCENT_DIM)
migrateButton.AutoButtonColor = false
migrateButton.Active = false
local cancelButton = makeButton(actionsRow, "Cancel", UDim2.new(0, 90, 1, 0), COLOR_ERROR_DIM)
cancelButton.AutoButtonColor = false
cancelButton.Active = false
cancelButton.Visible = false
local retryFailedButton = makeButton(actionsRow, "Resume Unfinished", UDim2.new(1, -338, 1, 0), COLOR_WARN)
retryFailedButton.AutoButtonColor = false
retryFailedButton.Active = false
retryFailedButton.Visible = false

-- Stats bar ------------------------------------------------------------

local statsBar = Instance.new("Frame")
statsBar.Size = UDim2.new(1, 0, 0, 0)
statsBar.AutomaticSize = Enum.AutomaticSize.Y
statsBar.BackgroundColor3 = COLOR_PANEL_ALT
statsBar.LayoutOrder = 5
statsBar.Parent = topSection
corner(statsBar, 6)

local statsPad = Instance.new("UIPadding")
statsPad.PaddingTop = UDim.new(0, 8)
statsPad.PaddingBottom = UDim.new(0, 8)
statsPad.PaddingLeft = UDim.new(0, 12)
statsPad.PaddingRight = UDim.new(0, 12)
statsPad.Parent = statsBar

local statsLabel = makeLabel(
	statsBar,
	"Success: 0    Failed: 0    Remaining: 0    Elapsed: 0:00    ETA: --:--    Concurrency: --",
	UDim2.new(1, 0, 0, 16),
	{ TextSize = 12, Color = COLOR_SUBTEXT, Wrapped = true }
)

-- Status + progress ------------------------------------------------------------

local statusLabel = makeLabel(topSection, "Click Scan to find animations to migrate.", UDim2.new(1, 0, 0, 18), {
	TextSize = 13,
	Color = COLOR_TEXT,
})
statusLabel.LayoutOrder = 6

local progressTrack = Instance.new("Frame")
progressTrack.Size = UDim2.new(1, 0, 0, 10)
progressTrack.BackgroundColor3 = COLOR_PANEL
progressTrack.LayoutOrder = 7
progressTrack.Parent = topSection
corner(progressTrack, 5)

local progressFill = Instance.new("Frame")
progressFill.Size = UDim2.new(0, 0, 1, 0)
progressFill.BackgroundColor3 = COLOR_ACCENT
progressFill.BorderSizePixel = 0
progressFill.Parent = progressTrack
corner(progressFill, 5)

local function setProgress(fraction: number)
	fraction = math.clamp(fraction, 0, 1)
	progressFill.Size = UDim2.new(fraction, 0, 1, 0)
end

-- Log filter row ------------------------------------------------------------

local logFilterRow = Instance.new("Frame")
logFilterRow.Size = UDim2.new(1, 0, 0, 26)
logFilterRow.BackgroundTransparency = 1
logFilterRow.LayoutOrder = 8
logFilterRow.Parent = topSection

local logFilterLayout = Instance.new("UIListLayout")
logFilterLayout.FillDirection = Enum.FillDirection.Horizontal
logFilterLayout.Padding = UDim.new(0, 8)
logFilterLayout.Parent = logFilterRow

makeLabel(logFilterRow, "Log:", UDim2.new(0, 34, 1, 0), { TextSize = 12, Color = COLOR_SUBTEXT })
local filterAllButton = makeButton(logFilterRow, "All", UDim2.new(0, 70, 1, 0), COLOR_ACCENT)
filterAllButton.AutoButtonColor = false
filterAllButton.TextSize = 12
local filterErrorsButton = makeButton(logFilterRow, "Errors only", UDim2.new(0, 90, 1, 0), COLOR_BG)
filterErrorsButton.AutoButtonColor = false
filterErrorsButton.TextSize = 12
filterErrorsButton.TextColor3 = COLOR_SUBTEXT
local clearLogButton = makeButton(logFilterRow, "Clear", UDim2.new(0, 70, 1, 0), COLOR_PANEL)
stroke(clearLogButton, COLOR_BORDER)
clearLogButton.TextSize = 12

-- Log panel ------------------------------------------------------------

local logFrame = Instance.new("ScrollingFrame")
logFrame.LayoutOrder = 2
logFrame.BackgroundColor3 = COLOR_PANEL
logFrame.BorderSizePixel = 0
logFrame.ScrollBarThickness = 6
logFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
logFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
logFrame.Parent = root
corner(logFrame, 8)
stroke(logFrame, COLOR_BORDER)

local logPad = Instance.new("UIPadding")
logPad.PaddingTop = UDim.new(0, 8)
logPad.PaddingBottom = UDim.new(0, 8)
logPad.PaddingLeft = UDim.new(0, 10)
logPad.PaddingRight = UDim.new(0, 10)
logPad.Parent = logFrame

local logLayout = Instance.new("UIListLayout")
logLayout.SortOrder = Enum.SortOrder.LayoutOrder
logLayout.Padding = UDim.new(0, 2)
logLayout.Parent = logFrame

local function resizeLogFrame()
	local available = root.AbsoluteSize.Y
		- rootPadding.PaddingTop.Offset
		- rootPadding.PaddingBottom.Offset
		- topSection.AbsoluteSize.Y
		- rootLayout.Padding.Offset
	logFrame.Size = UDim2.new(1, 0, 0, math.max(available, 140))
end

root:GetPropertyChangedSignal("AbsoluteSize"):Connect(resizeLogFrame)
topSection:GetPropertyChangedSignal("AbsoluteSize"):Connect(resizeLogFrame)
task.defer(resizeLogFrame)

local logOrderCounter = 0
local showErrorsOnly = false

local function applyLogFilter()
	for _, child in ipairs(logFrame:GetChildren()) do
		if child:IsA("TextLabel") then
			local isError = child:GetAttribute("IsError") == true
			child.Visible = (not showErrorsOnly) or isError
		end
	end
end

filterAllButton.MouseButton1Click:Connect(function()
	showErrorsOnly = false
	filterAllButton.BackgroundColor3 = COLOR_ACCENT
	filterAllButton.TextColor3 = Color3.new(1, 1, 1)
	filterErrorsButton.BackgroundColor3 = COLOR_BG
	filterErrorsButton.TextColor3 = COLOR_SUBTEXT
	applyLogFilter()
end)

filterErrorsButton.MouseButton1Click:Connect(function()
	showErrorsOnly = true
	filterErrorsButton.BackgroundColor3 = COLOR_ACCENT
	filterErrorsButton.TextColor3 = Color3.new(1, 1, 1)
	filterAllButton.BackgroundColor3 = COLOR_BG
	filterAllButton.TextColor3 = COLOR_SUBTEXT
	applyLogFilter()
end)

local function appendLog(text: string, color: Color3?, isError: boolean?)
	logOrderCounter += 1
	local line = Instance.new("TextLabel")
	line.Text = text
	line.Size = UDim2.new(1, 0, 0, 16)
	line.AutomaticSize = Enum.AutomaticSize.Y
	line.BackgroundTransparency = 1
	line.Font = Enum.Font.Code
	line.TextSize = 12
	line.TextColor3 = color or COLOR_TEXT
	line.TextXAlignment = Enum.TextXAlignment.Left
	line.TextWrapped = true
	line.LayoutOrder = logOrderCounter
	line:SetAttribute("IsError", isError == true)
	line.Visible = (not showErrorsOnly) or (isError == true)
	line.Parent = logFrame

	task.defer(function()
		logFrame.CanvasPosition = Vector2.new(0, math.max(0, logFrame.AbsoluteCanvasSize.Y))
	end)

	print(("[RCE Migrator] %s"):format(text))
end

local function clearLog()
	for _, child in ipairs(logFrame:GetChildren()) do
		if child:IsA("TextLabel") then
			child:Destroy()
		end
	end
	logOrderCounter = 0
end

clearLogButton.MouseButton1Click:Connect(clearLog)

----------------------------------------------------------------------
-- Tree helpers
----------------------------------------------------------------------

type ScanEntry = { path: { string }, kf: KeyframeSequence }

local function resolvePath(rootInst: Instance, pathParts: { string }): Instance?
	local current = rootInst
	for _, part in ipairs(pathParts) do
		local child = current:FindFirstChild(part)
		if not child then
			return nil
		end
		current = child
	end
	return current
end

local function ensureFolderPath(rootInst: Instance, pathParts: { string }): Instance
	-- No yields occur in this function, so it is safe under concurrent
	-- worker coroutines (Luau's cooperative scheduling means this body
	-- runs atomically between yield points).
	local current = rootInst
	for _, part in ipairs(pathParts) do
		local child = current:FindFirstChild(part)
		if not child then
			local folder = Instance.new("Folder")
			folder.Name = part
			folder.Parent = current
			child = folder
		end
		current = child
	end
	return current
end

local function findAllKeyframeSequences(container: Instance, currentPath: { string }, results: { ScanEntry })
	for _, child in ipairs(container:GetChildren()) do
		local newPath = table.clone(currentPath)
		table.insert(newPath, child.Name)

		if child:IsA("KeyframeSequence") then
			table.insert(results, { path = newPath, kf = child :: KeyframeSequence })
		else
			findAllKeyframeSequences(child, newPath, results)
		end
	end
end

----------------------------------------------------------------------
-- Publish + rewire
----------------------------------------------------------------------

local function publishKeyframeSequence(kf: KeyframeSequence, animationName: string, groupId: number?): (number?, string?)
	local params: { [string]: any } = {
		Name = animationName,
		Description = "Migrated via RCE Animation Migrator",
	}
	if groupId then
		params.CreatorType = Enum.AssetCreatorType.Group
		params.CreatorId = groupId
	end

	local pcallOk, statusOrErr, assetId = pcall(function()
		return AssetService:CreateAssetAsync(kf, Enum.AssetType.Animation, params)
	end)

	if not pcallOk then
		return nil, tostring(statusOrErr)
	end

	if statusOrErr == Enum.CreateAssetResult.Success then
		return assetId, nil
	end

	return nil, ("%s%s"):format(tostring(statusOrErr), assetId and (" -- " .. tostring(assetId)) or "")
end


local function findOrCreateAnimationInstance(container: Instance, name: string): Animation
	local existing = container:FindFirstChild(name)
	if existing and existing:IsA("Animation") then
		return existing
	end
	if existing then
		existing:Destroy()
	end

	local anim = Instance.new("Animation")
	anim.Name = name
	anim.Parent = container
	return anim
end

----------------------------------------------------------------------
-- Scan / Migrate state machine
----------------------------------------------------------------------

local isBusy = false
local cancelRequested = false
local lastScanResults: { ScanEntry }? = nil
local lastFailedEntries: { ScanEntry }? = nil

local function setButtonsForIdle(canMigrate: boolean)
	scanButton.Active = true
	scanButton.AutoButtonColor = true
	scanButton.BackgroundColor3 = COLOR_PANEL

	migrateButton.Active = canMigrate
	migrateButton.AutoButtonColor = canMigrate
	migrateButton.BackgroundColor3 = canMigrate and COLOR_ACCENT or COLOR_ACCENT_DIM

	cancelButton.Visible = false
	cancelButton.Active = false

	retryFailedButton.Visible = lastFailedEntries ~= nil and #lastFailedEntries > 0
	retryFailedButton.Active = retryFailedButton.Visible
end

local function setButtonsForRunning()
	scanButton.Active = false
	scanButton.AutoButtonColor = false
	migrateButton.Active = false
	migrateButton.AutoButtonColor = false
	migrateButton.BackgroundColor3 = COLOR_ACCENT_DIM
	cancelButton.Visible = true
	cancelButton.Active = true
	retryFailedButton.Visible = false
	retryFailedButton.Active = false
end

cancelButton.MouseButton1Click:Connect(function()
	if isBusy then
		cancelRequested = true
		appendLog("Cancel requested -- finishing in-flight uploads, then stopping...", COLOR_WARN)
	end
end)

local function parseGroupId(): number?
	if not uploadTargetIsGroup then
		return nil
	end
	local text = groupIdBox.Text:gsub("%s+", "")
	if text == "" then
		appendLog("Group upload selected but no Group ID entered -- publishing under your account instead.", COLOR_WARN)
		return nil
	end
	local n = tonumber(text)
	if not n then
		appendLog(("Invalid Group ID '%s' -- publishing under your account instead."):format(text), COLOR_WARN)
		return nil
	end
	return n
end

local function formatDuration(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local m = seconds // 60
	local s = seconds % 60
	return ("%d:%02d"):format(m, s)
end

local function doScan()
	if isBusy then
		return
	end
	isBusy = true
	setButtonsForRunning()
	cancelButton.Visible = false
	scanButton.Active = false
	clearLog()
	setProgress(0)
	statusLabel.Text = "Scanning source tree..."
	statusLabel.TextColor3 = COLOR_SUBTEXT

	local sourceRoot = resolvePath(ReplicatedFirst, SOURCE_PATH)
	if not sourceRoot then
		local msg = ("Source path not found: ReplicatedFirst/%s"):format(table.concat(SOURCE_PATH, "/"))
		appendLog(msg, COLOR_ERROR, true)
		statusLabel.Text = msg
		statusLabel.TextColor3 = COLOR_ERROR
		isBusy = false
		setButtonsForIdle(false)
		return
	end

	local destRoot = resolvePath(ReplicatedStorage, DEST_PATH)
	if not destRoot then
		local msg = ("Destination path not found: ReplicatedStorage/%s"):format(table.concat(DEST_PATH, "/"))
		appendLog(msg, COLOR_ERROR, true)
		statusLabel.Text = msg
		statusLabel.TextColor3 = COLOR_ERROR
		isBusy = false
		setButtonsForIdle(false)
		return
	end

	local found: { ScanEntry } = {}
	findAllKeyframeSequences(sourceRoot, {}, found)
	lastScanResults = found
	lastFailedEntries = nil

	appendLog(("Found %d KeyframeSequence(s):"):format(#found), COLOR_TEXT)
	for _, entry in ipairs(found) do
		appendLog("  " .. table.concat(entry.path, "/"), COLOR_SUBTEXT)
	end

	statusLabel.Text = ("Found %d animation(s). Click Migrate to publish and rewire."):format(#found)
	statusLabel.TextColor3 = COLOR_TEXT
	isBusy = false
	setButtonsForIdle(#found > 0)
end

-- Core migration routine, parameterized over which entries to process so it
-- can be reused for both "Migrate" (full scan) and "Resume Unfinished".
local function runMigrationOnEntries(entries: { ScanEntry }, label: string)
	if isBusy then
		return
	end
	isBusy = true
	cancelRequested = false
	setButtonsForRunning()
	clearLog()
	setProgress(0)

	local destRoot = resolvePath(ReplicatedStorage, DEST_PATH)
	if not destRoot then
		local msg = ("Destination path not found: ReplicatedStorage/%s"):format(table.concat(DEST_PATH, "/"))
		appendLog(msg, COLOR_ERROR, true)
		statusLabel.Text = msg
		statusLabel.TextColor3 = COLOR_ERROR
		isBusy = false
		setButtonsForIdle(true)
		return
	end

	local groupId = parseGroupId()
	local total = #entries

	appendLog(("Starting %s of %d animation(s), all in parallel."):format(label, total), COLOR_TEXT)

	local successCount = 0
	local interruptedCount = 0 -- items still mid-retry when Cancel was pressed
	local completedCount = 0 -- successCount + interruptedCount
	local retryingNowCount = 0 -- items currently past their first failed attempt
	local totalRetryAttempts = 0 -- cumulative extra attempts across all items, for visibility
	local newFailedEntries: { ScanEntry } = {}

	local function publishUntilSuccess(
		kf: KeyframeSequence,
		animationName: string,
		displayPath: string
	): (number?, number)
		local attempt = 0
		local countedAsRetrying = false
		while true do
			attempt += 1
			if cancelRequested then
				if countedAsRetrying then
					retryingNowCount -= 1
				end
				return nil, attempt
			end

			local assetId, err = publishKeyframeSequence(kf, animationName, groupId)
			if assetId then
				if countedAsRetrying then
					retryingNowCount -= 1
				end
				return assetId, attempt
			end

			totalRetryAttempts += 1
			if not countedAsRetrying then
				countedAsRetrying = true
				retryingNowCount += 1
			end

			task.wait(math.min(RETRY_MAX_DELAY, RETRY_BASE_DELAY * (2 ^ math.min(attempt - 1, 6))))
		end
	end

	local startTime = os.clock()

	local function updateStats()
		local elapsed = os.clock() - startTime
		local avgPerItem = completedCount > 0 and (elapsed / completedCount) or 0
		local remaining = total - completedCount
		local eta = avgPerItem > 0 and (avgPerItem * remaining) or -1
		statsLabel.Text = (
			"Success: %d    Retrying now: %d    Remaining: %d    Total retries: %d\nElapsed: %s    ETA: %s"
		):format(
			successCount,
			retryingNowCount,
			remaining,
			totalRetryAttempts,
			formatDuration(elapsed),
			eta >= 0 and formatDuration(eta) or "--:--"
		)
	end
	updateStats()

	local function processEntry(i: number)
		local entry = entries[i]
		local relPath = entry.path
		local kf = entry.kf
		local kfName = relPath[#relPath]
		local folderParts = table.clone(relPath)
		table.remove(folderParts, #folderParts)
		local displayPath = table.concat(relPath, "/")

		local assetId, attempts = publishUntilSuccess(kf, kfName, displayPath)

		if not assetId then
			-- Only reachable via cancellation mid-retry -- not a permanent
			-- failure, just unfinished work to pick up again later.
			interruptedCount += 1
			table.insert(newFailedEntries, entry)
			appendLog(("[%d/%d] CANCELLED %s (was on attempt %d)"):format(i, total, displayPath, attempts), COLOR_WARN, true)
		else
			local destFolder = ensureFolderPath(destRoot, folderParts)
			local animInstance = findOrCreateAnimationInstance(destFolder, kfName)
			local oldId = animInstance.AnimationId
			animInstance.AnimationId = ("rbxassetid://%d"):format(assetId)
			successCount += 1
			local retrySuffix = attempts > 1 and (" (%d attempts)"):format(attempts) or ""
			appendLog(
				("[%d/%d] OK %s (%s -> rbxassetid://%d)%s"):format(
					i,
					total,
					displayPath,
					oldId ~= "" and oldId or "empty",
					assetId,
					retrySuffix
				),
				COLOR_SUCCESS
			)
		end

		completedCount += 1
		setProgress(completedCount / total)
		statusLabel.Text = cancelRequested and ("Cancelling... %d/%d complete"):format(completedCount, total)
			or ("Migrating... %d/%d complete"):format(completedCount, total)
		statusLabel.TextColor3 = COLOR_TEXT
		updateStats()
	end

	-- Fire every entry at once -- no concurrency cap, no worker pool.
	local doneEvent = Instance.new("BindableEvent")
	local remainingToFinish = total

	if total == 0 then
		doneEvent:Fire()
	else
		for i = 1, total do
			task.spawn(function()
				if not cancelRequested then
					processEntry(i)
				else
					local entry = entries[i]
					interruptedCount += 1
					table.insert(newFailedEntries, entry)
					completedCount += 1
				end
				remainingToFinish -= 1
				if remainingToFinish == 0 then
					doneEvent:Fire()
				end
			end)
		end
	end
	doneEvent.Event:Wait()

	lastFailedEntries = newFailedEntries

	local summary = cancelRequested
		and ("Cancelled. Success: %d | Interrupted (unfinished): %d | Total retries made: %d"):format(
			successCount,
			interruptedCount,
			totalRetryAttempts
		)
		or ("Done. All %d animation(s) published successfully. Total retries needed: %d"):format(
			successCount,
			totalRetryAttempts
		)
	appendLog(summary, cancelRequested and COLOR_WARN or COLOR_SUCCESS)
	statusLabel.Text = summary
	statusLabel.TextColor3 = cancelRequested and COLOR_WARN or COLOR_SUCCESS
	updateStats()

	isBusy = false
	cancelRequested = false
	setButtonsForIdle(true)
end

local function doMigrate()
	if not lastScanResults then
		return
	end
	runMigrationOnEntries(lastScanResults, "migration")
end

local function doResumeUnfinished()
	if not lastFailedEntries or #lastFailedEntries == 0 then
		return
	end
	runMigrationOnEntries(lastFailedEntries, "resume")
end

----------------------------------------------------------------------
-- Wire up
----------------------------------------------------------------------

scanButton.MouseButton1Click:Connect(function()
	task.spawn(doScan)
end)

migrateButton.MouseButton1Click:Connect(function()
	task.spawn(doMigrate)
end)

retryFailedButton.MouseButton1Click:Connect(function()
	task.spawn(doResumeUnfinished)
end)

print("[RCE Migrator] Plugin loaded. Open the panel from the Plugins toolbar.")
