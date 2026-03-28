--[[
    LOADER BIANN v3.2 (GitHub Only - Fixed API)
    - Mengambil daftar file JSON langsung dari GitHub API dengan robust error handling
    - Playback smooth, speed change tanpa blink
    - Hanya GitHub, cache lokal opsional
]]

repeat task.wait() until game:IsLoaded()

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local LP = Players.LocalPlayer

-- Konfigurasi
local DATA_FOLDER = "RecorderBiannRecords"
local RECORDS_FOLDER = DATA_FOLDER .. "/records"
if not isfolder(DATA_FOLDER) then makefolder(DATA_FOLDER) end
if not isfolder(RECORDS_FOLDER) then makefolder(RECORDS_FOLDER) end

local GITHUB_BASE_URL = "https://raw.githubusercontent.com/JungGuysYak/AutoWalk/main/records/"
local GITHUB_FILE_LIST_URL = "https://api.github.com/repos/JungGuysYak/AutoWalk/contents/records"

-- State
local isWalking = false
local walkPaused = false
local walkLoop = false
local walkSpeed = 1.0
local walkIndex = 1
local walkHB = nil
local currentWalk = nil
local selectedRecord = nil
local githubRecords = {}
local originalWalkSpeed = 16

-- Playback time tracking
local playbackTime = 0
local lastUpdateTime = 0
local totalDur = 0
local yOffset = 0

-- UI elements (akan diisi saat GUI dibuat)
local notifLabel = nil
local frame = nil

-- ==================== NOTIF (ditempatkan di awal) ====================
local function notif(msg, color, dur)
    print("[Loader]", msg)
    if notifLabel then
        notifLabel.Text = msg
        notifLabel.TextColor3 = color or Color3.fromRGB(255,255,255)
        notifLabel.Visible = true
        task.delay(dur or 2.5, function()
            if notifLabel then notifLabel.Visible = false end
        end)
    end
end

-- ==================== HELPER ====================
local function getHRP()
    local c = LP.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function getHum()
    local c = LP.Character
    return c and c:FindFirstChild("Humanoid")
end

local function getGroundLevel(pos)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Blacklist
    params.FilterDescendantsInstances = {LP.Character}
    local origin = Vector3.new(pos.X, pos.Y + 5, pos.Z)
    local direction = Vector3.new(0, -15, 0)
    local result = Workspace:Raycast(origin, direction, params)
    if result then return result.Position.Y end
    return pos.Y - 3
end

-- ==================== GITHUB (FIXED) ====================
local function fetchGitHubFileList()
    local success, response = pcall(function()
        if syn and syn.request then
            local res = syn.request({ Url = GITHUB_FILE_LIST_URL, Method = "GET" })
            return res.Body
        else
            return game:HttpGet(GITHUB_FILE_LIST_URL)
        end
    end)
    if not success then
        notif("Gagal ambil daftar GitHub: " .. tostring(response), Color3.fromRGB(255,100,100))
        print("[Loader] HTTP error:", response)
        return {}
    end

    -- Debug: tampilkan potongan respons
    print("[Loader] GitHub API response (first 300 chars):", string.sub(response, 1, 300))

    local ok, data = pcall(function() return HttpService:JSONDecode(response) end)
    if not ok or type(data) ~= "table" then
        notif("Respons GitHub tidak valid", Color3.fromRGB(255,100,100))
        return {}
    end

    -- Cek jika respons adalah error (misal rate limit)
    if data.message then
        notif("GitHub API error: " .. data.message, Color3.fromRGB(255,100,100))
        print("[Loader] GitHub API error:", data.message)
        return {}
    end

    local files = {}
    -- data harus berupa array of objects
    for _, item in ipairs(data) do
        if type(item) == "table" and item.name and type(item.name) == "string" then
            if item.name:match("%.json$") then
                local name = item.name:gsub("%.json$", "")
                table.insert(files, name)
            end
        end
    end
    table.sort(files)
    print("[Loader] Found files:", table.concat(files, ", "))
    return files
end

local function downloadGitHubRecord(name)
    local url = GITHUB_BASE_URL .. name .. ".json"
    local success, content = pcall(function()
        if syn and syn.request then
            local res = syn.request({ Url = url, Method = "GET" })
            return res.Body
        else
            return game:HttpGet(url)
        end
    end)
    if not success then return false end
    local fileName = RECORDS_FOLDER .. "/" .. name .. ".json"
    writefile(fileName, content)
    return true
end

local function loadRecord(name)
    local fileName = RECORDS_FOLDER .. "/" .. name .. ".json"
    if isfile(fileName) then
        local ok, data = pcall(function() return HttpService:JSONDecode(readfile(fileName)) end)
        if ok and data then
            currentWalk = data
            return true
        end
    end
    if downloadGitHubRecord(name) then
        local ok, data = pcall(function() return HttpService:JSONDecode(readfile(fileName)) end)
        if ok and data then
            currentWalk = data
            return true
        end
    end
    return false
end

local function refreshGitHubRecords()
    githubRecords = fetchGitHubFileList()
end

-- ==================== PLAYBACK CORE ====================
local function binarySearch(frames, time)
    local lo, hi = 1, #frames
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if frames[mid].time <= time then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo
end

local function smoothstep(t)
    t = math.clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

local function stopWalking()
    isWalking = false
    walkPaused = false
    if walkHB then walkHB:Disconnect(); walkHB = nil end
    local hrp = getHRP()
    local hum = getHum()
    if hrp then
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
    end
    if hum then
        hum.AutoRotate = true
        hum.WalkSpeed = originalWalkSpeed
        hum:ChangeState(Enum.HumanoidStateType.Running)
    end
    notif("⏹️ Stopped", Color3.fromRGB(220,220,220))
end

local function pauseWalking()
    if not isWalking then return end
    walkPaused = not walkPaused
    if walkPaused then
        notif("⏸️ Paused", Color3.fromRGB(255,180,60))
    else
        lastUpdateTime = tick()
        notif("▶️ Resumed", Color3.fromRGB(100,255,150))
    end
end

local function startWalking()
    if not currentWalk then
        notif("❌ Pilih rekaman dulu", Color3.fromRGB(255,100,100))
        return
    end
    if isWalking then
        notif("⚠️ Sudah berjalan", Color3.fromRGB(255,180,60))
        return
    end

    local frames = currentWalk.frames
    if #frames < 2 then
        notif("❌ Rekaman terlalu pendek", Color3.fromRGB(255,100,100))
        return
    end

    local hrp = getHRP()
    local hum = getHum()
    if not hrp or not hum then
        notif("❌ Character tidak siap", Color3.fromRGB(255,100,100))
        return
    end

    originalWalkSpeed = hum.WalkSpeed
    local firstFrame = frames[1]
    local recordedGround = firstFrame.groundLevel or (firstFrame.position.y - (firstFrame.hipHeight or 5.33))
    local groundAtTarget = getGroundLevel(Vector3.new(firstFrame.position.x, firstFrame.position.y, firstFrame.position.z))
    yOffset = groundAtTarget - recordedGround

    hrp.CFrame = CFrame.new(firstFrame.position.x, firstFrame.position.y + yOffset, firstFrame.position.z)
    hrp.AssemblyLinearVelocity = Vector3.zero
    hrp.AssemblyAngularVelocity = Vector3.zero

    hum.AutoRotate = false
    hum.WalkSpeed = originalWalkSpeed
    hum:ChangeState(Enum.HumanoidStateType.Running)

    task.wait(0.1)

    isWalking = true
    walkPaused = false
    playbackTime = 0
    totalDur = frames[#frames].time
    lastUpdateTime = tick()

    notif("▶️ " .. currentWalk.name, Color3.fromRGB(100,255,150))

    local lastFrameIdx = 1
    local lastVelocity = Vector3.zero
    local wasJumping = false

    local function doJump()
        if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
    end

    local function doLand()
        if hum then hum:ChangeState(Enum.HumanoidStateType.Running) end
    end

    if walkHB then walkHB:Disconnect() end
    walkHB = RunService.Heartbeat:Connect(function()
        if not isWalking then
            if walkHB then walkHB:Disconnect() end
            walkHB = nil
            return
        end
        if walkPaused then
            lastUpdateTime = tick()
            return
        end

        local now = tick()
        local dt = now - lastUpdateTime
        lastUpdateTime = now
        if dt > 0.1 then dt = 0.1 end

        playbackTime = playbackTime + dt * walkSpeed

        if playbackTime >= totalDur then
            if walkLoop then
                playbackTime = playbackTime - totalDur
                local firstF = frames[1]
                hrp.CFrame = CFrame.new(firstF.position.x, firstF.position.y + yOffset, firstF.position.z)
                hrp.AssemblyLinearVelocity = Vector3.zero
                lastVelocity = Vector3.zero
                lastFrameIdx = 1
                notif("🔁 Loop", Color3.fromRGB(150,220,255), 1)
            else
                stopWalking()
            end
            return
        end

        local frameIdx = binarySearch(frames, playbackTime)
        local nextIdx = math.min(frameIdx + 1, #frames)
        lastFrameIdx = frameIdx
        walkIndex = frameIdx

        local f1 = frames[frameIdx]
        local f2 = frames[nextIdx]

        local deltaTime = f2.time - f1.time
        local t = (playbackTime - f1.time) / (deltaTime > 0 and deltaTime or 0.001)
        t = math.clamp(t, 0, 1)
        local smoothT = smoothstep(t)

        local posX = f1.position.x + (f2.position.x - f1.position.x) * smoothT
        local posZ = f1.position.z + (f2.position.z - f1.position.z) * smoothT
        local posY = f1.position.y + (f2.position.y - f1.position.y) * smoothT + yOffset

        local rot1 = f1.rotation or 0
        local rot2 = f2.rotation or 0
        local rot = rot1 + (rot2 - rot1) * smoothT
        local newCF = CFrame.new(posX, posY, posZ) * CFrame.Angles(0, rot, 0)

        if f1.cf_right and f2.cf_right then
            local function lerpVec(v1, v2, a)
                return Vector3.new(v1.x + (v2.x - v1.x)*a,
                                   v1.y + (v2.y - v1.y)*a,
                                   v1.z + (v2.z - v1.z)*a)
            end
            local right = lerpVec(f1.cf_right, f2.cf_right, smoothT)
            local up = lerpVec(f1.cf_up, f2.cf_up, smoothT)
            newCF = CFrame.fromMatrix(Vector3.new(posX, posY, posZ), right, up)
        end

        hrp.CFrame = newCF

        local vel1 = Vector3.new(f1.velocity.x, f1.velocity.y, f1.velocity.z)
        local vel2 = Vector3.new(f2.velocity.x, f2.velocity.y, f2.velocity.z)
        local targetVel = vel1:Lerp(vel2, smoothT)
        local newVel = lastVelocity * 0.85 + targetVel * 0.15
        if newVel.Magnitude > 50 then newVel = newVel.Unit * 50 end
        hrp.AssemblyLinearVelocity = newVel
        hrp.AssemblyAngularVelocity = Vector3.zero

        local moveDir = Vector3.new(f1.moveDirection.x, 0, f1.moveDirection.z)
        if moveDir.Magnitude > 0.01 then
            hum:Move(moveDir, true)
        else
            hum:Move(Vector3.zero, true)
        end

        if f1.jumping and not wasJumping then
            doJump()
        elseif not f1.jumping and wasJumping then
            doLand()
        end
        wasJumping = f1.jumping

        lastVelocity = newVel
    end)
end

-- ==================== LOAD SELECTED ====================
local function loadSelectedRecord()
    if not selectedRecord then return end
    if loadRecord(selectedRecord) then
        notif("📂 " .. selectedRecord, Color3.fromRGB(100,255,150))
    else
        notif("❌ Gagal muat " .. selectedRecord, Color3.fromRGB(255,100,100))
    end
end

-- ==================== GUI ====================
local function createGUI()
    local old = LP.PlayerGui:FindFirstChild("LoaderBiann")
    if old then old:Destroy() end

    local gui = Instance.new("ScreenGui")
    gui.Name = "LoaderBiann"
    gui.ResetOnSpawn = false
    gui.Parent = LP:WaitForChild("PlayerGui")

    local W, H = 360, 500
    frame = Instance.new("Frame", gui)
    frame.BackgroundColor3 = Color3.fromRGB(10,10,14)
    frame.BorderSizePixel = 0
    frame.Position = UDim2.new(0.5,-W/2,0.5,-H/2)
    frame.Size = UDim2.new(0,W,0,H)
    frame.Active = true
    frame.Draggable = true
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0,12)

    local fs = Instance.new("UIStroke", frame)
    fs.Color = Color3.fromRGB(0,180,255)
    fs.Thickness = 1.5

    local titleBar = Instance.new("Frame", frame)
    titleBar.BackgroundColor3 = Color3.fromRGB(0,120,180)
    titleBar.BorderSizePixel = 0
    titleBar.Size = UDim2.new(1,0,0,36)
    Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0,12)

    local titleLbl = Instance.new("TextLabel", titleBar)
    titleLbl.BackgroundTransparency = 1
    titleLbl.Position = UDim2.new(0,12,0,0)
    titleLbl.Size = UDim2.new(1,-40,1,0)
    titleLbl.Font = Enum.Font.GothamBold
    titleLbl.Text = "🎬 LOADER BIANN v3.2"
    titleLbl.TextColor3 = Color3.fromRGB(255,255,255)
    titleLbl.TextSize = 12
    titleLbl.TextXAlignment = Enum.TextXAlignment.Left

    local closeBtn = Instance.new("TextButton", titleBar)
    closeBtn.BackgroundColor3 = Color3.fromRGB(200,50,50)
    closeBtn.BorderSizePixel = 0
    closeBtn.Position = UDim2.new(1,-32,0,6)
    closeBtn.Size = UDim2.new(0,24,0,24)
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.Text = "✕"
    closeBtn.TextColor3 = Color3.fromRGB(255,255,255)
    closeBtn.TextSize = 12
    Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0,6)
    closeBtn.MouseButton1Click:Connect(function() frame.Visible = false end)

    local function mkBtn(x,y,w,h,text,r,g,b)
        local btn = Instance.new("TextButton", frame)
        btn.BackgroundColor3 = Color3.fromRGB(r,g,b)
        btn.BorderSizePixel = 0
        btn.Position = UDim2.new(0,x,0,y)
        btn.Size = UDim2.new(0,w,0,h)
        btn.Font = Enum.Font.GothamBold
        btn.Text = text
        btn.TextColor3 = Color3.fromRGB(255,255,255)
        btn.TextSize = 12
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0,6)
        return btn
    end

    local function mkDiv(y)
        local d = Instance.new("Frame", frame)
        d.BackgroundColor3 = Color3.fromRGB(25,35,50)
        d.BorderSizePixel = 0
        d.Position = UDim2.new(0,12,0,y)
        d.Size = UDim2.new(1,-24,0,1.5)
    end

    local function mkLbl(y,text)
        local lbl = Instance.new("TextLabel", frame)
        lbl.BackgroundTransparency = 1
        lbl.Position = UDim2.new(0,12,0,y)
        lbl.Size = UDim2.new(1,-24,0,16)
        lbl.Font = Enum.Font.GothamBold
        lbl.Text = text
        lbl.TextColor3 = Color3.fromRGB(0,180,255)
        lbl.TextSize = 10
        lbl.TextXAlignment = Enum.TextXAlignment.Left
    end

    mkLbl(42, "PLAYBACK")
    local playBtn = mkBtn(12,60,86,30,"▶ PLAY",25,155,85)
    local pauseBtn = mkBtn(104,60,86,30,"⏸ PAUSE",180,120,20)
    local stopBtn = mkBtn(196,60,86,30,"⏹ STOP",160,40,40)

    local loopBtn = mkBtn(12,96,86,26,"🔁 Loop: OFF",35,35,55)
    loopBtn.TextSize = 11
    local speedMinus = mkBtn(104,96,28,26,"−",35,55,90)
    local speedLbl = Instance.new("TextLabel", frame)
    speedLbl.BackgroundTransparency = 1
    speedLbl.Position = UDim2.new(0,136,0,96)
    speedLbl.Size = UDim2.new(0,48,0,26)
    speedLbl.Font = Enum.Font.GothamBold
    speedLbl.Text = "1.00x"
    speedLbl.TextColor3 = Color3.fromRGB(255,210,40)
    speedLbl.TextSize = 12
    local speedPlus = mkBtn(188,96,28,26,"+",35,55,90)

    mkDiv(128)

    mkLbl(134, "REKAMAN DARI GITHUB")
    local refreshBtn = mkBtn(134,128,80,20,"🔄 Refresh",25,50,90)
    refreshBtn.TextSize = 10

    local listFrame = Instance.new("ScrollingFrame", frame)
    listFrame.BackgroundColor3 = Color3.fromRGB(14,14,20)
    listFrame.BorderSizePixel = 0
    listFrame.Position = UDim2.new(0,12,0,150)
    listFrame.Size = UDim2.new(1,-24,0,260)
    listFrame.ScrollBarThickness = 4
    listFrame.ScrollBarImageColor3 = Color3.fromRGB(0,160,230)
    listFrame.CanvasSize = UDim2.new(0,0,0,0)
    listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    Instance.new("UICorner", listFrame).CornerRadius = UDim.new(0,6)

    local ll = Instance.new("UIListLayout", listFrame)
    ll.Padding = UDim.new(0,3)
    ll.SortOrder = Enum.SortOrder.LayoutOrder
    local lp = Instance.new("UIPadding", listFrame)
    lp.PaddingTop = UDim.new(0,6)
    lp.PaddingLeft = UDim.new(0,6)
    lp.PaddingRight = UDim.new(0,6)

    local statusLabel = Instance.new("TextLabel", frame)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Position = UDim2.new(0,12,0,416)
    statusLabel.Size = UDim2.new(1,-24,0,14)
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.Text = "Siap"
    statusLabel.TextColor3 = Color3.fromRGB(100,120,140)
    statusLabel.TextSize = 10

    notifLabel = Instance.new("TextLabel", frame)
    notifLabel.BackgroundColor3 = Color3.fromRGB(0,80,150)
    notifLabel.BorderSizePixel = 0
    notifLabel.Position = UDim2.new(0,12,0,436)
    notifLabel.Size = UDim2.new(1,-24,0,48)
    notifLabel.Font = Enum.Font.Gotham
    notifLabel.Text = ""
    notifLabel.TextColor3 = Color3.fromRGB(255,255,255)
    notifLabel.TextSize = 10
    notifLabel.TextWrapped = true
    notifLabel.Visible = false
    Instance.new("UICorner", notifLabel).CornerRadius = UDim.new(0,6)

    -- Render list
    local rowCache = {}
    local function addEmptyLabel()
        local e = Instance.new("TextLabel", listFrame)
        e.Name = "__empty"
        e.BackgroundTransparency = 1
        e.Size = UDim2.new(1,-12,0,32)
        e.Font = Enum.Font.Gotham
        e.Text = "Tidak ada rekaman di GitHub"
        e.TextColor3 = Color3.fromRGB(70,80,100)
        e.TextSize = 11
    end

    local function renderList()
        for _,c in pairs(listFrame:GetChildren()) do
            if c:IsA("Frame") or c:IsA("TextLabel") then c:Destroy() end
        end
        rowCache = {}
        if #githubRecords == 0 then addEmptyLabel(); return end
        for i, recName in ipairs(githubRecords) do
            local isSel = (selectedRecord == recName)
            local row = Instance.new("Frame", listFrame)
            row.Name = "row_"..recName
            row.LayoutOrder = i
            row.BackgroundColor3 = isSel and Color3.fromRGB(0,70,120) or Color3.fromRGB(20,20,30)
            row.BorderSizePixel = 0
            row.Size = UDim2.new(1,-12,0,32)
            Instance.new("UICorner", row).CornerRadius = UDim.new(0,6)
            rowCache[recName] = row

            local nb = Instance.new("TextButton", row)
            nb.BackgroundTransparency = 1
            nb.Position = UDim2.new(0,8,0,0)
            nb.Size = UDim2.new(1,-16,1,0)
            nb.Font = isSel and Enum.Font.GothamBold or Enum.Font.Gotham
            nb.Text = (isSel and "▶ " or "  ")..recName
            nb.TextColor3 = isSel and Color3.fromRGB(0,210,255) or Color3.fromRGB(160,175,200)
            nb.TextSize = 11
            nb.TextXAlignment = Enum.TextXAlignment.Left
            nb.TextTruncate = Enum.TextTruncate.AtEnd
            nb.MouseButton1Click:Connect(function()
                if selectedRecord and rowCache[selectedRecord] then
                    local oldRow = rowCache[selectedRecord]
                    if oldRow and oldRow.Parent then
                        oldRow.BackgroundColor3 = Color3.fromRGB(20,20,30)
                        local oldNb = oldRow:FindFirstChildOfClass("TextButton")
                        if oldNb then
                            oldNb.Font = Enum.Font.Gotham
                            oldNb.Text = "  "..selectedRecord
                            oldNb.TextColor3 = Color3.fromRGB(160,175,200)
                        end
                    end
                end
                selectedRecord = recName
                row.BackgroundColor3 = Color3.fromRGB(0,70,120)
                nb.Font = Enum.Font.GothamBold
                nb.Text = "▶ "..recName
                nb.TextColor3 = Color3.fromRGB(0,210,255)
                loadSelectedRecord()
            end)
        end
    end

    -- Events
    refreshBtn.MouseButton1Click:Connect(function()
        notif("🔄 Mengambil daftar dari GitHub...", Color3.fromRGB(130,190,255))
        refreshGitHubRecords()
        renderList()
        notif("✅ " .. #githubRecords .. " rekaman ditemukan", Color3.fromRGB(100,255,150))
    end)

    playBtn.MouseButton1Click:Connect(startWalking)
    pauseBtn.MouseButton1Click:Connect(pauseWalking)
    stopBtn.MouseButton1Click:Connect(stopWalking)

    loopBtn.MouseButton1Click:Connect(function()
        walkLoop = not walkLoop
        loopBtn.Text = walkLoop and "🔁 Loop: ON" or "🔁 Loop: OFF"
        loopBtn.BackgroundColor3 = walkLoop and Color3.fromRGB(0,120,65) or Color3.fromRGB(35,35,55)
    end)

    speedMinus.MouseButton1Click:Connect(function()
        walkSpeed = math.max(walkSpeed - 0.25, 0.25)
        speedLbl.Text = string.format("%.2fx", walkSpeed)
    end)

    speedPlus.MouseButton1Click:Connect(function()
        walkSpeed = math.min(walkSpeed + 0.25, 4.0)
        speedLbl.Text = string.format("%.2fx", walkSpeed)
    end)

    -- Status update
    task.spawn(function()
        while gui and gui.Parent do
            if isWalking and currentWalk then
                local curFrame = walkIndex or 1
                statusLabel.Text = string.format("▶ %s | %d / %d | %.2fx", currentWalk.name, curFrame, currentWalk.totalFrames or #currentWalk.frames, walkSpeed)
                statusLabel.TextColor3 = Color3.fromRGB(80,220,130)
            else
                statusLabel.Text = "⏹ Idle"
                statusLabel.TextColor3 = Color3.fromRGB(100,120,140)
            end
            task.wait(0.2)
        end
    end)

    -- Load pertama
    refreshGitHubRecords()
    renderList()
end

-- ==================== START ====================
createGUI()
print("====================================")
print("🎬 LOADER BIANN v3.2 - Fixed API")
print("✅ Mengambil daftar dari JungGuysYak/AutoWalk")
print("✅ File JSON di-cache lokal")
print("✅ Tekan F untuk toggle GUI")
print("====================================")

UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.F then
        if frame then frame.Visible = not frame.Visible end
    end
end)