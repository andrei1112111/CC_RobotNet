local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local Dashboard = {}
Dashboard.__index = Dashboard

local function getTurtles(state)
    local list = {}
    for _, turtle in pairs(state.turtles or {}) do
        list[#list + 1] = turtle
    end
    table.sort(list, function(a, b)
        local aName = string.lower(tostring(a.name or ""))
        local bName = string.lower(tostring(b.name or ""))
        if aName == bName then
            return (a.computerId or 0) < (b.computerId or 0)
        end
        return aName < bName
    end)
    return list
end

local function getWorkers(state, taskId)
    local workers = {}
    for _, turtle in pairs(state.turtles or {}) do
        if turtle.taskId == taskId then
            workers[#workers + 1] = turtle
        end
    end
    table.sort(workers, function(a, b)
        return tostring(a.name or "") < tostring(b.name or "")
    end)
    return workers
end

local function taskSummary(state, task, now)
    local workers = getWorkers(state, task.id)
    if #workers == 0 then
        return workers, task.statusText or task.state or "Awaiting worker"
    end

    local completed = 0
    local progressSum = 0
    local progressCount = 0
    local latestStatus = nil
    local latestStatusAt = -1

    for _, turtle in ipairs(workers) do
        if turtle.taskState == "completed" or turtle.taskState == "done" then
            completed = completed + 1
        end
        if type(turtle.progress) == "number" then
            progressSum = progressSum + turtle.progress
            progressCount = progressCount + 1
        end
        if type(turtle.statusText) == "string" and turtle.statusText ~= "" then
            local statusAt = turtle.lastTelemetryAt or 0
            if statusAt >= latestStatusAt then
                latestStatusAt = statusAt
                latestStatus = turtle.statusText
            end
        end
    end

    local pieces = { tostring(#workers) .. " robots" }
    if progressCount > 0 then
        pieces[#pieces + 1] = string.format("avg %.0f%%", progressSum / progressCount)
    end
    if completed > 0 then
        pieces[#pieces + 1] = tostring(completed) .. "/" .. tostring(#workers) .. " done"
    end
    if latestStatus then
        pieces[#pieces + 1] = latestStatus
    end

    return workers, table.concat(pieces, " | ")
end

local function positionText(position)
    if type(position) ~= "table" then return "No GPS" end
    return string.format("%.0f, %.0f, %.0f", position.x, position.y, position.z)
end

local KEYPAD_COLS = 3
local KEYPAD_ROWS = 5
local KEYPAD = {
    { "7", "7" }, { "8", "8" }, { "9", "9" },
    { "4", "4" }, { "5", "5" }, { "6", "6" },
    { "1", "1" }, { "2", "2" }, { "3", "3" },
    { "-", "-" }, { "0", "0" }, { ".", "." },
    { "DEL", "back" }, { "OK", "ok" }, { "X", "cancel" }
}

local function sortedArgNames(args)
    local names = {}
    for name in pairs(args or {}) do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

function Dashboard.new(config, state, taskCatalog, taskInstances, robotnet)
    local monitor, monitorName = peripheral.find("monitor")
    return setmetatable({
        config = config,
        state = state,
        taskCatalog = taskCatalog,
        taskInstances = taskInstances,
        robotnet = robotnet,
        monitor = monitor,
        monitorName = monitorName,
        width = 0,
        height = 0,
        activeTab = "turtles",
        selectedTurtleId = nil,
        selectedTaskId = nil,
        page = { turtles = 1, tasks = 1 },
        rowStart = 6,
        creating = false,
        createPhase = "select",
        createDefinitions = {},
        createDefinition = nil,
        createArgNames = {},
        createArgIndex = 0,
        createArgs = {},
        createBuffer = "",
        createError = nil
    }, Dashboard)
end

function Dashboard:writeAt(x, y, value, fg, bg, maxWidth)
    if not self.monitor then return end
    local available = maxWidth or math.max(0, self.width - x + 1)
    if available <= 0 or y < 1 or y > self.height then return end

    self.monitor.setCursorPos(x, y)
    self.monitor.setTextColor(fg or colors.white)
    self.monitor.setBackgroundColor(bg or colors.black)
    self.monitor.write(Utils.fit(value, available))
end

function Dashboard:fillRow(y, bg)
    self:writeAt(1, y, "", colors.white, bg, self.width)
    if self.monitor then
        self.monitor.setCursorPos(1, y)
        self.monitor.setBackgroundColor(bg)
        self.monitor.write(string.rep(" ", self.width))
    end
end

function Dashboard:updateSize()
    if not self.monitor then return end
    self.width, self.height = self.monitor.getSize()
end

function Dashboard:drawHeader()
    local w = self.width
    self:fillRow(1, colors.gray)
    self:writeAt(2, 1, "CC_RobotNet / CONTROL", colors.white, colors.gray, math.min(28, w - 2))

    local turtleCount = 0
    for _ in pairs(self.state.turtles or {}) do turtleCount = turtleCount + 1 end
    local taskCount = #(self.taskInstances:getAll())
    local summary = tostring(turtleCount) .. " TURTLES  |  " .. tostring(taskCount) .. " TASKS"
    local summaryWidth = Utils.utf8Length(summary)
    self:writeAt(math.max(1, w - summaryWidth - 1), 1, summary, colors.lightGray, colors.gray, summaryWidth)

    local tabs = {
        { id = "turtles", label = "Turtles" },
        { id = "tasks", label = "Tasks" },
        { id = "map", label = "Map" }
    }
    local tabWidth = math.floor(w / 3)

    self:fillRow(2, colors.black)
    for index, tab in ipairs(tabs) do
        local x = (index - 1) * tabWidth + 1
        local width = index == 3 and (w - x + 1) or tabWidth
        local bg = self.activeTab == tab.id and colors.blue or colors.black
        local fg = self.activeTab == tab.id and colors.white or colors.lightGray
        self:writeAt(x, 2, string.rep(" ", width), fg, bg, width)
        self:writeAt(x, 2, tab.label, fg, bg, width)
    end

    self:fillRow(3, colors.gray)
    self:writeAt(2, 3, "LIVE CC_RobotNet TELEMETRY", colors.lightGray, colors.gray, math.min(32, w - 2))
end

function Dashboard:drawPager(total, page, rowsPerPage)
    local pages = math.max(1, math.ceil(total / math.max(1, rowsPerPage)))
    self:fillRow(self.height, colors.gray)
    self:writeAt(2, self.height, "<", colors.white, colors.gray, 2)
    self:writeAt(5, self.height, tostring(page) .. "/" .. tostring(pages), colors.white, colors.gray, 12)
    self:writeAt(math.max(1, self.width - 2), self.height, ">", colors.white, colors.gray, 2)
    if self.width > 50 then
        self:writeAt(math.floor(self.width / 2), self.height, "Tap a row for details", colors.lightGray, colors.gray, math.floor(self.width / 2))
    end
end

function Dashboard:drawTurtleList()
    local turtles = getTurtles(self.state)
    self:writeAt(2, 4, "Turtles: " .. tostring(#turtles), colors.white, colors.black, math.min(36, self.width - 2))

    local nameWidth = math.max(10, math.floor(self.width * 0.19))
    local taskWidth = math.max(12, math.floor(self.width * 0.22))
    local posWidth = math.max(14, math.floor(self.width * 0.18))
    local nameX = 3
    local taskX = nameX + nameWidth + 1
    local posX = taskX + taskWidth + 1
    local statusX = posX + posWidth + 1
    local statusWidth = math.max(1, self.width - statusX + 1)

    self:fillRow(5, colors.gray)
    self:writeAt(1, 5, " ", colors.white, colors.gray, 1)
    self:writeAt(nameX, 5, "Name", colors.white, colors.gray, nameWidth)
    self:writeAt(taskX, 5, "Current task", colors.white, colors.gray, taskWidth)
    self:writeAt(posX, 5, "GPS X, Y, Z", colors.white, colors.gray, posWidth)
    self:writeAt(statusX, 5, "Status / progress", colors.white, colors.gray, statusWidth)

    local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
    local page = self.page.turtles or 1
    local startIndex = (page - 1) * rowsPerPage + 1
    local stopIndex = math.min(#turtles, startIndex + rowsPerPage - 1)
    local now = Utils.now()

    for index = startIndex, stopIndex do
        local turtle = turtles[index]
        local y = self.rowStart + (index - startIndex)
        local health, healthText = self.robotnet:getHealth(turtle, now)
        local dotColor = health == "green" and colors.lime
            or (health == "yellow" and colors.yellow or colors.red)
        local task = self.taskInstances:getById(turtle.taskId)
        local taskName = task and task.label or (turtle.taskId or "—")
        local status = turtle.statusText or turtle.taskState or "—"
        if type(turtle.progress) == "number" then
            status = string.format("%.0f%% | %s", turtle.progress, status)
        end

        self:writeAt(1, y, "●", dotColor, colors.black, 1)
        self:writeAt(nameX, y, turtle.name or ("turtle-" .. tostring(turtle.computerId)), colors.white, colors.black, nameWidth)
        self:writeAt(taskX, y, taskName, colors.lightBlue, colors.black, taskWidth)
        self:writeAt(posX, y, positionText(turtle.position), colors.lightGray, colors.black, posWidth)
        self:writeAt(statusX, y, status, colors.white, colors.black, statusWidth)
    end

    if #turtles == 0 then
        self:writeAt(3, 7, "No turtles have registered yet.", colors.lightGray, colors.black, self.width - 4)
    end

    self:drawPager(#turtles, page, rowsPerPage)
end

function Dashboard:drawTurtleDetail()
    local turtle = self.state.turtles[tostring(self.selectedTurtleId)]
    if not turtle then
        self.selectedTurtleId = nil
        return self:drawTurtleList()
    end

    local now = Utils.now()
    local health, healthText = self.robotnet:getHealth(turtle, now)
    local dotColor = health == "green" and colors.lime
        or (health == "yellow" and colors.yellow or colors.red)
    local task = self.taskInstances:getById(turtle.taskId)
    local taskLabel = task and task.label or (turtle.taskId or "No task")

    self:writeAt(2, 4, "< BACK", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, tostring(turtle.name or "Turtle") .. "  (#" .. tostring(turtle.computerId) .. ")", colors.white, colors.black, self.width - 17)
    self:writeAt(2, 6, "Network status:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 6, healthText, dotColor, colors.black, self.width - 28)
    self:writeAt(2, 7, "Current task:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 7, taskLabel, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 8, "Task ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 8, turtle.taskId or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 9, "Task state:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 9, turtle.taskState or "—", colors.white, colors.black, self.width - 28)

    local progress = type(turtle.progress) == "number" and string.format("%.1f%%", turtle.progress) or "not set"
    self:writeAt(2, 10, "Progress:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 10, progress, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 11, "Turtle report:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 11, turtle.statusText or "—", colors.white, colors.black, self.width - 28)

    self:writeAt(2, 13, "Last GPS position:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 13, positionText(turtle.position), colors.white, colors.black, self.width - 33)
    self:writeAt(2, 14, "Position source:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 14, turtle.positionSource or "unknown", colors.white, colors.black, self.width - 33)
    self:writeAt(2, 15, "Heading:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 15, turtle.heading or "—", colors.white, colors.black, self.width - 33)

    local lastPongAge = turtle.lastPongAt and Utils.formatAge(now - turtle.lastPongAt) or "not answered yet"
    local lastTelemetryAge = turtle.lastTelemetryAt and Utils.formatAge(now - turtle.lastTelemetryAt) or "not sent yet"
    self:writeAt(2, 17, "Last Ping:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 17, lastPongAge, colors.white, colors.black, self.width - 33)
    self:writeAt(2, 18, "Last telemetry:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 18, lastTelemetryAge, colors.white, colors.black, self.width - 33)

    local returnText = turtle.canReturnHome == false and "NO — turtle reported an error" or "Yes / unknown"
    local returnColor = turtle.canReturnHome == false and colors.red or colors.lime
    self:writeAt(2, 20, "Can return home:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 20, returnText, returnColor, colors.black, self.width - 33)

    if turtle.fuel ~= nil then
        local fuelText = tostring(turtle.fuel)
        if turtle.fuelLimit then fuelText = fuelText .. " / " .. tostring(turtle.fuelLimit) end
        self:writeAt(2, 21, "Fuel:", colors.lightGray, colors.black, 30)
        self:writeAt(32, 21, fuelText, colors.white, colors.black, self.width - 33)
    end
end

function Dashboard:drawTaskList()
    local tasks = self.taskInstances:getAll()
    self:writeAt(2, 4, "Assigned tasks: " .. tostring(#tasks), colors.white, colors.black, math.max(1, self.width - 25))
    self:writeAt(math.max(1, self.width - 22), 4, "+ CREATE", colors.lime, colors.black, 20)

    local labelWidth = math.max(14, math.floor(self.width * 0.20))
    local argsWidth = math.max(18, math.floor(self.width * 0.32))
    local workersWidth = 9
    local labelX = 2
    local argsX = labelX + labelWidth + 1
    local workersX = argsX + argsWidth + 1
    local statusX = workersX + workersWidth + 1
    local statusWidth = math.max(1, self.width - statusX + 1)

    self:fillRow(5, colors.gray)
    self:writeAt(labelX, 5, "Task / label", colors.white, colors.gray, labelWidth)
    self:writeAt(argsX, 5, "Entered arguments", colors.white, colors.gray, argsWidth)
    self:writeAt(workersX, 5, "Robots", colors.white, colors.gray, workersWidth)
    self:writeAt(statusX, 5, "Worker status", colors.white, colors.gray, statusWidth)

    local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
    local page = self.page.tasks or 1
    local startIndex = (page - 1) * rowsPerPage + 1
    local stopIndex = math.min(#tasks, startIndex + rowsPerPage - 1)
    local now = Utils.now()

    for index = startIndex, stopIndex do
        local task = tasks[index]
        local y = self.rowStart + (index - startIndex)
        local workers, summary = taskSummary(self.state, task, now)
        local args = Utils.safeJson(task.args)
        self:writeAt(labelX, y, task.label .. " [" .. task.id .. "]", colors.white, colors.black, labelWidth)
        self:writeAt(argsX, y, args, colors.lightBlue, colors.black, argsWidth)
        self:writeAt(workersX, y, tostring(#workers), colors.white, colors.black, workersWidth)
        self:writeAt(statusX, y, summary, colors.lightGray, colors.black, statusWidth)
    end

    if #tasks == 0 then
        self:writeAt(3, 7, "No tasks have been created yet.", colors.lightGray, colors.black, self.width - 4)
        self:writeAt(3, 8, "Press + CREATE and pick a template from GitHub tasks.json.", colors.lightGray, colors.black, self.width - 4)
    end

    self:drawPager(#tasks, page, rowsPerPage)
end

function Dashboard:drawTaskDetail()
    local task = self.taskInstances:getById(self.selectedTaskId)
    if not task then
        self.selectedTaskId = nil
        return self:drawTaskList()
    end

    local workers = getWorkers(self.state, task.id)
    local now = Utils.now()
    local _, summary = taskSummary(self.state, task, now)

    self:writeAt(2, 4, "< BACK", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, task.label, colors.white, colors.black, self.width - 17)
    self:writeAt(2, 6, "Task instance ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 6, task.id, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 7, "Template ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 7, task.definitionId or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 8, "Description:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 8, task.description or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 9, "Status:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 9, summary or task.statusText or task.state or "Awaiting worker", colors.white, colors.black, self.width - 28)

    self:writeAt(2, 11, "Entered arguments:", colors.lightGray, colors.black, self.width - 4)
    local args = Utils.safeJson(task.args)
    local y = 12
    local remaining = args
    local lineWidth = math.max(1, self.width - 4)
    while remaining ~= "" and y < math.min(self.height - 4, 20) do
        local line = Utils.utf8Sub(remaining, lineWidth)
        if line == "" then break end
        self:writeAt(3, y, line, colors.lightBlue, colors.black, lineWidth)
        remaining = remaining:sub(#line + 1)
        y = y + 1
    end

    local workersY = math.min(22, math.max(y + 1, 16))
    self:writeAt(2, workersY, "Workers: " .. tostring(#workers), colors.white, colors.black, self.width - 4)
    local workerLimit = math.max(0, self.height - workersY - 2)
    for index = 1, math.min(#workers, workerLimit) do
        local turtle = workers[index]
        local health = self.robotnet:getHealth(turtle, now)
        local dotColor = health == "green" and colors.lime
            or (health == "yellow" and colors.yellow or colors.red)
        local status = turtle.statusText or turtle.taskState or "—"
        if type(turtle.progress) == "number" then
            status = string.format("%.0f%% | %s", turtle.progress, status)
        end
        local text = tostring(turtle.name) .. "  (#" .. tostring(turtle.computerId) .. ")  " .. status
        self:writeAt(2, workersY + index, "●", dotColor, colors.black, 1)
        self:writeAt(4, workersY + index, text, colors.white, colors.black, self.width - 5)
    end
end

function Dashboard:drawMapPlaceholder()
    self:writeAt(2, 5, "Fleet map", colors.white, colors.black, self.width - 4)
    self:writeAt(2, 7, "This tab is reserved.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 8, "The base plan, GPS coordinates and routes will appear here later.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 10, "The server is currently saving each turtle's last position.", colors.lightGray, colors.black, self.width - 4)
end

function Dashboard:drawButton(x, y, w, label, fg, bg)
    self:writeAt(x, y, string.rep(" ", w), fg, bg, w)
    self:writeAt(x, y, label, fg, bg, w)
end

function Dashboard:keypadGeometry()
    local keyW = math.max(1, math.floor(self.width / KEYPAD_COLS))
    local top = self.height - KEYPAD_ROWS + 1
    return keyW, top
end

function Dashboard:drawKeypad()
    local keyW, top = self:keypadGeometry()
    if top < 2 then return end

    for index, key in ipairs(KEYPAD) do
        local col = (index - 1) % KEYPAD_COLS
        local row = math.floor((index - 1) / KEYPAD_COLS)
        local x = col * keyW + 1
        local y = top + row

        local fg, bg = colors.white, colors.gray
        if key[2] == "ok" then
            fg, bg = colors.black, colors.lime
        elseif key[2] == "cancel" then
            fg, bg = colors.black, colors.red
        end

        self:drawButton(x, y, keyW, key[1], fg, bg)
    end
end

function Dashboard:keypadKeyAt(x, y)
    local keyW, top = self:keypadGeometry()
    if y < top or y >= top + KEYPAD_ROWS then return nil end

    local col = math.floor((x - 1) / keyW)
    if col < 0 or col >= KEYPAD_COLS then return nil end

    local row = y - top
    return KEYPAD[row * KEYPAD_COLS + col + 1]
end

function Dashboard:drawCreate()
    self:fillRow(1, colors.gray)
    self:writeAt(2, 1, "CREATE TASK", colors.white, colors.gray, self.width - 3)

    if self.createPhase == "select" then
        self:drawCreateSelect()
    else
        self:drawCreateArgs()
    end

    self:drawKeypad()
end

function Dashboard:drawCreateSelect()
    local _, top = self:keypadGeometry()
    local bodyEnd = math.max(2, top - 3)

    self:writeAt(2, 3, "Choose a template:", colors.lightGray, colors.black, self.width - 4)

    local y = 4
    for index, def in ipairs(self.createDefinitions) do
        if y > bodyEnd then break end
        self:writeAt(3, y, string.format("%d. %s", index, def.label), colors.white, colors.black, self.width - 5)
        y = y + 1
        if def.description and def.description ~= "" and y <= bodyEnd then
            self:writeAt(5, y, def.description, colors.lightGray, colors.black, self.width - 7)
            y = y + 1
        end
    end

    if #self.createDefinitions == 0 then
        self:writeAt(3, 5, "No templates available.", colors.red, colors.black, self.width - 5)
    end

    if self.createError then
        self:writeAt(2, top - 2, self.createError, colors.red, colors.black, self.width - 4)
    end
    self:writeAt(2, top - 1, "Number: " .. self.createBuffer .. "_", colors.lime, colors.black, self.width - 4)
end

function Dashboard:drawCreateArgs()
    local _, top = self:keypadGeometry()
    local def = self.createDefinition
    local name = self.createArgNames[self.createArgIndex]
    local argType = def and def.args[name] or "numeric"

    self:writeAt(2, 3, "Template: " .. tostring(def and def.label or ""), colors.white, colors.black, self.width - 4)
    self:writeAt(2, 4, string.format("Arg %d/%d", self.createArgIndex, #self.createArgNames), colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 5, tostring(name) .. " (" .. tostring(argType) .. ")", colors.white, colors.black, self.width - 4)

    if argType == "boolean" then
        self:writeAt(2, 7, "1 = true, 0 = false", colors.lightGray, colors.black, self.width - 4)
    elseif argType == "string" then
        self:writeAt(2, 7, "Digits only on the touch screen", colors.lightGray, colors.black, self.width - 4)
    end

    if self.createError then
        self:writeAt(2, top - 2, self.createError, colors.red, colors.black, self.width - 4)
    end
    self:writeAt(2, top - 1, "Value: " .. self.createBuffer .. "_", colors.lime, colors.black, self.width - 4)
end

function Dashboard:startCreate()
    local definitions = self.taskCatalog:getTasks()
    self.creating = true
    self.createPhase = "select"
    self.createDefinitions = definitions or {}
    self.createDefinition = nil
    self.createArgNames = {}
    self.createArgIndex = 0
    self.createArgs = {}
    self.createBuffer = ""
    self.createError = nil
end

function Dashboard:resetCreate()
    self.creating = false
    self.activeTab = "tasks"
    self.selectedTaskId = nil
    self.createPhase = "select"
    self.createDefinitions = {}
    self.createDefinition = nil
    self.createArgNames = {}
    self.createArgIndex = 0
    self.createArgs = {}
    self.createBuffer = ""
    self.createError = nil
end

function Dashboard:parseBuffer(argType)
    if argType == "numeric" then
        local value = tonumber(self.createBuffer)
        if value == nil or value ~= value or value == math.huge or value == -math.huge then
            return nil, "Enter a valid number"
        end
        return value
    elseif argType == "boolean" then
        if self.createBuffer == "1" then return true end
        if self.createBuffer == "0" then return false end
        return nil, "Enter 1 (true) or 0 (false)"
    elseif argType == "string" then
        if self.createBuffer ~= "" then
            return self.createBuffer
        end
        return nil, "Enter a value"
    end
    return nil, "Unsupported argument type"
end

function Dashboard:createConfirm()
    if self.createPhase == "select" then
        local number = tonumber(self.createBuffer)
        if not number or number ~= math.floor(number) or number < 1 or number > #self.createDefinitions then
            self.createError = "Enter a valid template number"
            return
        end

        local def = self.createDefinitions[number]
        self.createArgNames = sortedArgNames(def.args)
        if #self.createArgNames == 0 then
            self.taskInstances:create(def.id, {})
            self:resetCreate()
            return
        end

        self.createDefinition = def
        self.createPhase = "args"
        self.createArgIndex = 1
        self.createArgs = {}
        self.createBuffer = ""
        self.createError = nil
        return
    end

    local def = self.createDefinition
    local name = self.createArgNames[self.createArgIndex]
    local argType = def and def.args[name] or "numeric"
    local value, err = self:parseBuffer(argType)
    if err then
        self.createError = err
        return
    end

    self.createArgs[name] = value
    self.createArgIndex = self.createArgIndex + 1
    self.createBuffer = ""
    self.createError = nil

    if self.createArgIndex > #self.createArgNames then
        self.taskInstances:create(def.id, self.createArgs)
        self:resetCreate()
    end
end

function Dashboard:onCreateTouch(x, y)
    local key = self:keypadKeyAt(x, y)
    if not key then return end

    local action = key[2]

    if action == "cancel" then
        self:resetCreate()
        return
    end

    if action == "back" then
        self.createBuffer = self.createBuffer:sub(1, -2)
        return
    end

    if action == "ok" then
        self:createConfirm()
        return
    end

    local ch = key[1]
    if ch == "-" then
        if self.createBuffer == "" then
            self.createBuffer = "-"
        end
    elseif ch == "." then
        if not self.createBuffer:find(".", 1, true) then
            if self.createBuffer == "" then
                self.createBuffer = "0."
            else
                self.createBuffer = self.createBuffer .. "."
            end
        end
    else
        self.createBuffer = self.createBuffer .. ch
    end
    self.createError = nil
end

function Dashboard:draw()
    if not self.monitor then return end
    self:updateSize()
    self.monitor.setBackgroundColor(colors.black)
    self.monitor.setTextColor(colors.white)
    self.monitor.clear()

    if self.creating then
        self:drawCreate()
        return
    end

    self:drawHeader()

    if self.activeTab == "turtles" then
        if self.selectedTurtleId then
            self:drawTurtleDetail()
        else
            self:drawTurtleList()
        end
    elseif self.activeTab == "tasks" then
        if self.selectedTaskId then
            self:drawTaskDetail()
        else
            self:drawTaskList()
        end
    else
        self:drawMapPlaceholder()
    end
end

function Dashboard:onTouch(x, y)
    if not x or not y then return end

    if self.creating then
        self:onCreateTouch(x, y)
        return
    end

    if y == 2 then
        local third = math.floor(self.width / 3)
        if x <= third then
            self.activeTab = "turtles"
        elseif x <= third * 2 then
            self.activeTab = "tasks"
        else
            self.activeTab = "map"
        end
        self.selectedTurtleId = nil
        self.selectedTaskId = nil
        return
    end

    if self.activeTab == "turtles" then
        if self.selectedTurtleId then
            if y == 4 and x <= 14 then
                self.selectedTurtleId = nil
            end
            return
        end

        local turtles = getTurtles(self.state)
        local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
        if y >= self.rowStart and y < self.rowStart + rowsPerPage then
            local index = (self.page.turtles - 1) * rowsPerPage + (y - self.rowStart) + 1
            local turtle = turtles[index]
            if turtle then self.selectedTurtleId = turtle.computerId end
        elseif y == self.height then
            if x <= 4 then
                self.page.turtles = math.max(1, self.page.turtles - 1)
            elseif x >= self.width - 4 then
                local maxPage = math.max(1, math.ceil(#turtles / rowsPerPage))
                self.page.turtles = math.min(maxPage, self.page.turtles + 1)
            end
        end
    elseif self.activeTab == "tasks" then
        if self.selectedTaskId then
            if y == 4 and x <= 14 then
                self.selectedTaskId = nil
            end
            return
        end

        if y == 4 and x >= self.width - 23 then
            self:startCreate()
            return
        end

        local tasks = self.taskInstances:getAll()
        local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
        if y >= self.rowStart and y < self.rowStart + rowsPerPage then
            local index = (self.page.tasks - 1) * rowsPerPage + (y - self.rowStart) + 1
            local task = tasks[index]
            if task then self.selectedTaskId = task.id end
        elseif y == self.height then
            if x <= 4 then
                self.page.tasks = math.max(1, self.page.tasks - 1)
            elseif x >= self.width - 4 then
                local maxPage = math.max(1, math.ceil(#tasks / rowsPerPage))
                self.page.tasks = math.min(maxPage, self.page.tasks + 1)
            end
        end
    end
end

function Dashboard:terminalFallbackLoop()
    while true do
        term.clear()
        term.setCursorPos(1, 1)
        print("CC_RobotNet SERVER - no monitor attached")
        print("Turtles: " .. tostring(#getTurtles(self.state)))
        print("Task instances: " .. tostring(#self.taskInstances:getAll()))
        print("Attach one contiguous Advanced Monitor wall (3x3 recommended).")
        sleep(5)
    end
end

function Dashboard:runLoop()
    if not self.monitor then
        return self:terminalFallbackLoop()
    end

    pcall(self.monitor.setTextScale, self.config.monitorTextScale)
    self:updateSize()
    self:draw()

    local timer = os.startTimer(self.config.dashboardRefreshSeconds)
    while true do
        local event, side, x, y = os.pullEvent()
        if event == "monitor_touch" then
            -- A contiguous monitor wall is exposed as one monitor peripheral.
            if side == self.monitorName or self.monitorName == nil then
                self:onTouch(x, y)
                self:draw()
            end
        elseif event == "monitor_resize" then
            self:draw()
        elseif event == "timer" and side == timer then
            self:draw()
            timer = os.startTimer(self.config.dashboardRefreshSeconds)
        end
    end
end

return Dashboard
