local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")

local Dashboard = {}
Dashboard.__index = Dashboard

local function getTurtles(state)
    local list = {}
    for _, turtle in pairs(state.turtles or {}) do
        if turtle.role ~= "chest_reviewer" then
            list[#list + 1] = turtle
        end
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

local function indexOf(list, value)
    for i, v in ipairs(list or {}) do
        if v == value then return i end
    end
    return nil
end

local TABS = { "turtles", "tasks", "chests", "service", "map" }

function Dashboard.new(config, state, taskCatalog, taskInstances, robotnet, chests, floppy, scheduler)
    local monitor, monitorName = peripheral.find("monitor")
    return setmetatable({
        config = config,
        state = state,
        taskCatalog = taskCatalog,
        taskInstances = taskInstances,
        robotnet = robotnet,
        chests = chests,
        floppy = floppy,
        scheduler = scheduler,
        monitor = monitor,
        monitorName = monitorName,
        width = 0,
        height = 0,
        activeTab = "turtles",
        selectedTurtleId = nil,
        selectedTaskId = nil,
        selectedChestId = nil,
        serviceMessage = nil,
        page = { turtles = 1, tasks = 1, chests = 1 },
        rowStart = 6,
        creating = false,
        createPhase = "select",
        createDefinitions = {},
        createDefinition = nil,
        createEditInstanceId = nil,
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
    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.role ~= "chest_reviewer" then turtleCount = turtleCount + 1 end
    end
    local taskCount = #(self.taskInstances:getAll())
    local summary = tostring(turtleCount) .. " TURTLES  |  " .. tostring(taskCount) .. " TASKS"
    local summaryWidth = Utils.utf8Length(summary)
    self:writeAt(math.max(1, w - summaryWidth - 1), 1, summary, colors.lightGray, colors.gray, summaryWidth)

    local tabs = {
        { id = "turtles", label = "Turtles" },
        { id = "tasks", label = "Tasks" },
        { id = "chests", label = "Chests" },
        { id = "service", label = "Service" },
        { id = "map", label = "Map" }
    }
    local tabWidth = math.floor(w / #tabs)

    self:fillRow(2, colors.black)
    for index, tab in ipairs(tabs) do
        local x = (index - 1) * tabWidth + 1
        local width = index == #tabs and (w - x + 1) or tabWidth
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
        local taskName = task and task.label or (turtle.taskId or turtle.systemTaskId or "—")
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
    local taskLabel = task and task.label or (turtle.taskId or turtle.systemTaskId or "No task")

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

-- The row where the SYSTEM section starts on the tasks tab.
function Dashboard:systemSectionY(tasks)
    local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
    local page = self.page.tasks or 1
    local startIndex = (page - 1) * rowsPerPage + 1
    local stopIndex = math.min(#tasks, startIndex + rowsPerPage - 1)
    if #tasks == 0 then return 10 end
    return self.rowStart + (stopIndex - startIndex) + 2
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
        local failed = task.state == "failed"
        self:writeAt(labelX, y, task.label .. " [" .. task.id .. "]", failed and colors.red or colors.white, colors.black, labelWidth)
        self:writeAt(argsX, y, args, colors.lightBlue, colors.black, argsWidth)
        self:writeAt(workersX, y, tostring(#workers), colors.white, colors.black, workersWidth)
        self:writeAt(statusX, y, summary, failed and colors.red or colors.lightGray, colors.black, statusWidth)
    end

    if #tasks == 0 then
        self:writeAt(3, 7, "No tasks have been created yet.", colors.lightGray, colors.black, self.width - 4)
        self:writeAt(3, 8, "Press + CREATE and pick a template from GitHub tasks.json.", colors.lightGray, colors.black, self.width - 4)
    end

    -- System tasks (fuel service): shown under the user tasks.
    local sysTasks = self.state.systemTasks or {}
    if #sysTasks > 0 then
        local sysY = self:systemSectionY(tasks)
        if sysY < self.height - 1 then
            self:writeAt(2, sysY, "SYSTEM:", colors.gray, colors.black, self.width - 4)
            self:drawButton(math.max(12, self.width - 11), sysY, 10, "RESET SYS", colors.black, colors.red)
            sysY = sysY + 1
            for _, sysTask in ipairs(sysTasks) do
                if sysY >= self.height - 1 then break end
                local what
                if sysTask.kind == "refillChest" then
                    what = "refill " .. tostring(sysTask.chestId)
                else
                    what = "move " .. tostring(sysTask.amount) .. " coal"
                end
                local who = "waiting"
                if sysTask.assignedTo then
                    local turtle = self.state.turtles[tostring(sysTask.assignedTo)]
                    who = turtle and (turtle.name or tostring(turtle.computerId)) or tostring(sysTask.assignedTo)
                end
                self:writeAt(4, sysY, string.format("p%d %s | %s", sysTask.priority, what, who), colors.yellow, colors.black, self.width - 6)
                sysY = sysY + 1
            end
        end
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

    local failed = task.state == "failed"

    self:writeAt(2, 4, "< BACK", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, task.label, colors.white, colors.black, self.width - 17)
    self:writeAt(2, 6, "Task instance ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 6, task.id, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 7, "Template ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 7, task.definitionId or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 8, "Description:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 8, task.description or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 9, "Status:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 9, summary or task.statusText or task.state or "Awaiting worker",
        failed and colors.red or colors.white, colors.black, self.width - 28)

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
    -- Leave the bottom rows free for the action buttons.
    local workerLimit = math.max(0, self.height - workersY - 3)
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

    self:drawButton(2, self.height, 12, "DELETE", colors.black, colors.red)
    self:drawButton(15, self.height, 16, "EDIT & RESTART", colors.black, colors.lime)
end

function Dashboard:drawMapPlaceholder()
    self:writeAt(2, 5, "Fleet map", colors.white, colors.black, self.width - 4)
    self:writeAt(2, 7, "This tab is reserved.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 8, "The base plan, GPS coordinates and routes will appear here later.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 10, "The server is currently saving each turtle's last position.", colors.lightGray, colors.black, self.width - 4)
end

function Dashboard:drawChestList()
    local chests = self.chests:getAll()
    local totalFuel = self.chests:totalFuel()
    self:writeAt(2, 4, "Chests: " .. tostring(#chests) .. "  Fuel: " .. tostring(totalFuel), colors.white, colors.black, math.max(1, self.width - 25))

    self:fillRow(5, colors.gray)
    self:writeAt(2, 5, "Name / kind", colors.white, colors.gray, 14)
    self:writeAt(17, 5, "Coal/items", colors.white, colors.gray, 10)
    self:writeAt(28, 5, "Position", colors.white, colors.gray, math.max(1, self.width - 28))

    local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
    local page = self.page.chests or 1
    local startIndex = (page - 1) * rowsPerPage + 1
    local stopIndex = math.min(#chests, startIndex + rowsPerPage - 1)

    for index = startIndex, stopIndex do
        local chest = chests[index]
        local y = self.rowStart + (index - startIndex)
        local kind = self.chests:effectiveKind(chest)
        local kindColor = kind == "fuel" and colors.orange or colors.lightBlue
        local store = self.chests:coal(chest)
        if kind == "resources" then
            store = 0
            for _, count in pairs(chest.items or {}) do
                store = store + (tonumber(count) or 0)
            end
        end
        self:writeAt(2, y, chest.name or chest.id, kindColor, colors.black, 14)
        self:writeAt(17, y, tostring(store), colors.white, colors.black, 10)
        self:writeAt(28, y, positionText(chest.position), colors.lightGray, colors.black, math.max(1, self.width - 28))
    end

    if #chests == 0 then
        self:writeAt(3, 7, "No chests registered yet.", colors.lightGray, colors.black, self.width - 4)
        self:writeAt(3, 8, "Boot a chest reviewer turtle on a trapped chest.", colors.lightGray, colors.black, self.width - 4)
    end

    self:drawPager(#chests, page, rowsPerPage)
end

function Dashboard:drawChestDetail()
    local chest = self.chests:getById(self.selectedChestId)
    if not chest then
        self.selectedChestId = nil
        return self:drawChestList()
    end

    local kind = self.chests:effectiveKind(chest)
    self:writeAt(2, 4, "< BACK", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, chest.name or chest.id, colors.white, colors.black, self.width - 17)
    self:writeAt(2, 5, "Type: " .. kind, kind == "fuel" and colors.orange or colors.lightBlue, colors.black, self.width - 4)
    self:writeAt(2, 6, "Position: " .. positionText(chest.position), colors.white, colors.black, self.width - 4)

    self:drawButton(2, 8, 20, "SWITCH TYPE", colors.black, colors.lime)

    self:writeAt(2, 10, "Contents:", colors.lightGray, colors.black, self.width - 4)
    local items = {}
    for name, count in pairs(chest.items or {}) do
        if (tonumber(count) or 0) > 0 then
            items[#items + 1] = { name = name, count = tonumber(count) }
        end
    end
    table.sort(items, function(a, b) return a.name < b.name end)

    local y = 11
    for _, item in ipairs(items) do
        if y >= self.height then break end
        self:writeAt(4, y, string.format("%s x%d", item.name, item.count), colors.white, colors.black, self.width - 6)
        y = y + 1
    end
end

function Dashboard:drawService()
    self:writeAt(2, 4, "Service / floppy writer", colors.white, colors.black, self.width - 4)

    local status = self.floppy:status()
    local statusText, statusColor = "Ready", colors.lime
    if status == "no_drive" then
        statusText, statusColor = "No disk drive attached", colors.red
    elseif status == "no_disk" then
        statusText, statusColor = "No floppy disk in the drive", colors.yellow
    end
    self:writeAt(2, 6, "Drive: " .. statusText, statusColor, colors.black, self.width - 4)

    self:drawButton(2, 8, 28, "1. WRITE TURTLE FLOPPY", colors.black, colors.lime)
    self:drawButton(2, 9, 28, "2. WRITE CHEST FLOPPY", colors.black, colors.orange)

    if self.serviceMessage then
        self:writeAt(2, 11, self.serviceMessage, colors.lightGray, colors.black, self.width - 4)
    end
end

function Dashboard:drawButton(x, y, w, label, fg, bg)
    self:writeAt(x, y, string.rep(" ", w), fg, bg, w)
    self:writeAt(x, y, label, fg, bg, w)
end

function Dashboard:keypadGeometry()
    local keyW = math.max(1, math.floor(self.width / KEYPAD_COLS))
    -- Bigger tap targets: two rows per key when the monitor is tall enough.
    local keyH = self.height >= 20 and 2 or 1
    local top = self.height - KEYPAD_ROWS * keyH + 1
    return keyW, keyH, top
end

function Dashboard:drawKeypad()
    local keyW, keyH, top = self:keypadGeometry()
    if top < 2 then return end

    for index, key in ipairs(KEYPAD) do
        local col = (index - 1) % KEYPAD_COLS
        local row = math.floor((index - 1) / KEYPAD_COLS)
        local x = col * keyW + 1
        local y = top + row * keyH

        local fg, bg = colors.white, colors.gray
        if key[2] == "ok" then
            fg, bg = colors.black, colors.lime
        elseif key[2] == "cancel" then
            fg, bg = colors.black, colors.red
        end

        -- Fill every row of the key with its colour, label on the first row.
        for dy = 0, keyH - 1 do
            self:writeAt(x, y + dy, string.rep(" ", keyW), fg, bg, keyW)
        end
        self:writeAt(x, y, key[1], fg, bg, keyW)
    end
end

function Dashboard:keypadKeyAt(x, y)
    local keyW, keyH, top = self:keypadGeometry()
    local total = KEYPAD_ROWS * keyH
    if y < top or y >= top + total then return nil end

    local col = math.floor((x - 1) / keyW)
    if col < 0 or col >= KEYPAD_COLS then return nil end

    local row = math.floor((y - top) / keyH)
    return KEYPAD[row * KEYPAD_COLS + col + 1]
end

function Dashboard:drawCreate()
    self:fillRow(1, colors.gray)
    self:writeAt(2, 1, self.createEditInstanceId and "EDIT TASK" or "CREATE TASK", colors.white, colors.gray, self.width - 3)

    if self.createPhase == "select" then
        self:drawCreateSelect()
    else
        self:drawCreateArgs()
    end

    self:drawKeypad()
end

function Dashboard:drawCreateSelect()
    local _, _, top = self:keypadGeometry()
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
    local _, _, top = self:keypadGeometry()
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

    if def and def.id == "supply" then
        if name == "priority" then
            self:writeAt(2, 7, "Higher = more urgent (default 6)", colors.lightGray, colors.black, self.width - 4)
        elseif name == "type" then
            self:writeAt(2, 7, "1 = fuel, 2 = resources", colors.lightGray, colors.black, self.width - 4)
        elseif name == "item" then
            self:writeAt(2, 7, "Resources in the network:", colors.lightGray, colors.black, self.width - 4)
            local resources = self.chests:resourceList()
            local y = 8
            for i, resource in ipairs(resources) do
                if y >= top - 3 then break end
                self:writeAt(4, y, string.format("%d. %s x%d", i, resource.name, resource.count), colors.white, colors.black, self.width - 6)
                y = y + 1
            end
            if #resources == 0 then
                self:writeAt(4, 8, "No resources in the network", colors.red, colors.black, self.width - 6)
            end
        elseif name == "count" then
            self:writeAt(2, 7, "Amount to deliver", colors.lightGray, colors.black, self.width - 4)
        elseif name == "x" then
            self:writeAt(2, 7, "Destination chest X", colors.lightGray, colors.black, self.width - 4)
        elseif name == "y" then
            self:writeAt(2, 7, "Destination chest Y", colors.lightGray, colors.black, self.width - 4)
        elseif name == "z" then
            self:writeAt(2, 7, "Destination chest Z", colors.lightGray, colors.black, self.width - 4)
        end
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
    self.createEditInstanceId = nil
    self.createArgNames = {}
    self.createArgIndex = 0
    self.createArgs = {}
    self.createBuffer = ""
    self.createError = nil
end

-- Start editing an existing task: same entry flow, fields pre-filled with
-- the current arguments.
function Dashboard:startEdit(instance)
    local def = self.taskCatalog:getById(instance.definitionId)
    if not def then return end

    self.creating = true
    self.createPhase = "args"
    self.createDefinitions = {}
    self.createDefinition = def
    self.createEditInstanceId = instance.id
    if def.id == "supply" then
        self.createArgNames = { "priority", "type", "item", "count", "x", "y", "z" }
    else
        self.createArgNames = sortedArgNames(def.args)
    end
    self.createArgIndex = 1
    self.createArgs = {}
    self.createBuffer = ""
    self.createError = nil
    self.createBuffer = self:editBufferFor(instance, self.createArgNames[1])
end

function Dashboard:editBufferFor(instance, name)
    local args = instance.args or {}
    if self.createDefinition and self.createDefinition.id == "supply" then
        if name == "type" then
            return args.type == "fuel" and "1" or "2"
        elseif name == "item" then
            if args.type == "resources" and args.item then
                local resources = self.chests:resourceList()
                for i, resource in ipairs(resources) do
                    if resource.name == args.item then return tostring(i) end
                end
            end
            return ""
        end
    end
    local value = args[name]
    return value ~= nil and tostring(value) or ""
end

function Dashboard:resetCreate()
    self.creating = false
    self.activeTab = "tasks"
    self.selectedTaskId = nil
    self.createPhase = "select"
    self.createDefinitions = {}
    self.createDefinition = nil
    self.createEditInstanceId = nil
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
        if def.id == "supply" then
            -- Fixed, user-friendly order for the supply task.
            self.createArgNames = { "priority", "type", "item", "count", "x", "y", "z" }
        else
            self.createArgNames = sortedArgNames(def.args)
        end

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

    -- Editing: pre-fill the next field with its current value.
    if self.createEditInstanceId then
        local instance = self.taskInstances:getById(self.createEditInstanceId)
        local nextName = self.createArgNames[self.createArgIndex]
        if instance and nextName then
            self.createBuffer = self:editBufferFor(instance, nextName)
        end
    end

    if self.createArgIndex > #self.createArgNames then
        local finalArgs = self.createArgs
        if def.id == "supply" then
            local resolved, resolveError = self:resolveSupplyArgs(self.createArgs)
            if resolveError then
                self.createError = resolveError
                -- Let the user fix the amount (or the resource number).
                self.createArgIndex = indexOf(self.createArgNames, "count") or #self.createArgNames
                self.createBuffer = ""
                if self.createEditInstanceId then
                    local instance = self.taskInstances:getById(self.createEditInstanceId)
                    if instance then
                        self.createBuffer = self:editBufferFor(instance, self.createArgNames[self.createArgIndex])
                    end
                end
                return
            end
            finalArgs = resolved
        end

        if self.createEditInstanceId then
            -- Stop the current worker; the task goes back to the queue and is
            -- reassigned with the new arguments.
            self:cancelTaskWorkers(self.createEditInstanceId)
            self.taskInstances:restart(self.createEditInstanceId, finalArgs)
        else
            self.taskInstances:create(def.id, finalArgs)
        end
        self:resetCreate()
    end
end

function Dashboard:resolveSupplyArgs(args)
    local priority = tonumber(args.priority) or 6
    local typeNumber = tonumber(args.type)
    local supplyType = typeNumber == 1 and "fuel" or "resources"

    local resolved = {
        priority = priority,
        type = supplyType,
        x = tonumber(args.x),
        y = tonumber(args.y),
        z = tonumber(args.z)
    }

    if supplyType == "resources" then
        local resources = self.chests:resourceList()
        local itemIndex = tonumber(args.item)
        local resource = resources[itemIndex]
        if not resource then
            return nil, "Pick a resource number from the list"
        end
        local count = tonumber(args.count)
        if not count or count < 1 then
            return nil, "Enter a valid amount"
        end
        if resource.count < count then
            return nil, string.format("Not enough %s (have %d)", resource.name, resource.count)
        end
        resolved.item = resource.name
        resolved.count = count
    end

    return resolved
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
    elseif self.activeTab == "chests" then
        if self.selectedChestId then
            self:drawChestDetail()
        else
            self:drawChestList()
        end
    elseif self.activeTab == "service" then
        self:drawService()
    else
        self:drawMapPlaceholder()
    end
end

-- Send CANCEL_TASK to every worker currently executing the task.
function Dashboard:cancelTaskWorkers(instanceId)
    for _, turtle in pairs(self.state.turtles or {}) do
        if turtle.taskId == instanceId then
            self.robotnet:sendCancel(turtle.computerId)
        end
    end
end

function Dashboard:onTouch(x, y)
    if not x or not y then return end

    if self.creating then
        self:onCreateTouch(x, y)
        return
    end

    if y == 2 then
        local tabWidth = math.floor(self.width / #TABS)
        local index = math.floor((x - 1) / tabWidth) + 1
        if index < 1 then index = 1 end
        if index > #TABS then index = #TABS end
        self.activeTab = TABS[index]
        self.selectedTurtleId = nil
        self.selectedTaskId = nil
        self.selectedChestId = nil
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
                return
            end
            if y == self.height then
                if x <= 14 then
                    -- Delete the task and cancel it on every worker.
                    local instance = self.taskInstances:getById(self.selectedTaskId)
                    if instance then
                        self:cancelTaskWorkers(instance.id)
                        self.taskInstances:remove(instance.id)
                    end
                    self.selectedTaskId = nil
                    return
                elseif x <= 31 then
                    -- Edit the arguments and requeue.
                    local instance = self.taskInstances:getById(self.selectedTaskId)
                    if instance then
                        self:startEdit(instance)
                    end
                    return
                end
            end
            return
        end

        if y == 4 and x >= self.width - 23 then
            self:startCreate()
            return
        end

        local tasks = self.taskInstances:getAll()
        if y == self:systemSectionY(tasks) and x >= self.width - 11 then
            -- Manual restart of all system tasks: they are dropped and the
            -- scheduler rebuilds them from the current chest state.
            if self.scheduler then
                self.scheduler:resetSystemTasks()
            end
            return
        end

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
    elseif self.activeTab == "chests" then
        if self.selectedChestId then
            local chest = self.chests:getById(self.selectedChestId)
            if not chest then
                self.selectedChestId = nil
                return
            end
            if y == 4 and x <= 14 then
                self.selectedChestId = nil
                return
            end
            if y == 8 and x <= 22 then
                local newKind = self.chests:effectiveKind(chest) == "fuel" and "resources" or "fuel"
                self.chests:setKind(chest.id, newKind)
                return
            end
            return
        end

        local chests = self.chests:getAll()
        local rowsPerPage = math.max(1, self.height - self.rowStart - 1)
        if y >= self.rowStart and y < self.rowStart + rowsPerPage then
            local index = (self.page.chests - 1) * rowsPerPage + (y - self.rowStart) + 1
            local chest = chests[index]
            if chest then self.selectedChestId = chest.id end
        elseif y == self.height then
            if x <= 4 then
                self.page.chests = math.max(1, self.page.chests - 1)
            elseif x >= self.width - 4 then
                local maxPage = math.max(1, math.ceil(#chests / rowsPerPage))
                self.page.chests = math.min(maxPage, self.page.chests + 1)
            end
        end
    elseif self.activeTab == "service" then
        if y == 8 and x <= 30 then
            local ok, err = self.floppy:write("turtle")
            self.serviceMessage = ok and "Floppy written: turtle installer" or tostring(err)
        elseif y == 9 and x <= 30 then
            local ok, err = self.floppy:write("chest_reviewer")
            self.serviceMessage = ok and "Floppy written: chest reviewer installer" or tostring(err)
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
