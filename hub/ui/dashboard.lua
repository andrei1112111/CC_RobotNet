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
        return workers, task.statusText or task.state or "Ожидает исполнителя"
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

    local pieces = { tostring(#workers) .. " роб." }
    if progressCount > 0 then
        pieces[#pieces + 1] = string.format("ср. %.0f%%", progressSum / progressCount)
    end
    if completed > 0 then
        pieces[#pieces + 1] = tostring(completed) .. "/" .. tostring(#workers) .. " готово"
    end
    if latestStatus then
        pieces[#pieces + 1] = latestStatus
    end

    return workers, table.concat(pieces, " | ")
end

local function positionText(position)
    if type(position) ~= "table" then return "Нет GPS" end
    return string.format("%.0f, %.0f, %.0f", position.x, position.y, position.z)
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
        rowStart = 6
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
        { id = "turtles", label = "Черепахи" },
        { id = "tasks", label = "Задачи" },
        { id = "map", label = "Карта" }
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
        self:writeAt(math.floor(self.width / 2), self.height, "Нажмите на строку для подробностей", colors.lightGray, colors.gray, math.floor(self.width / 2))
    end
end

function Dashboard:drawTurtleList()
    local turtles = getTurtles(self.state)
    self:writeAt(2, 4, "Черепахи: " .. tostring(#turtles), colors.white, colors.black, math.min(36, self.width - 2))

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
    self:writeAt(nameX, 5, "Имя", colors.white, colors.gray, nameWidth)
    self:writeAt(taskX, 5, "Текущая задача", colors.white, colors.gray, taskWidth)
    self:writeAt(posX, 5, "GPS X, Y, Z", colors.white, colors.gray, posWidth)
    self:writeAt(statusX, 5, "Статус / прогресс", colors.white, colors.gray, statusWidth)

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
        self:writeAt(3, 7, "Пока ни одна черепаха не зарегистрировалась.", colors.lightGray, colors.black, self.width - 4)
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
    local taskLabel = task and task.label or (turtle.taskId or "Нет задачи")

    self:writeAt(2, 4, "< НАЗАД", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, tostring(turtle.name or "Turtle") .. "  (#" .. tostring(turtle.computerId) .. ")", colors.white, colors.black, self.width - 17)
    self:writeAt(2, 6, "Сетевой статус:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 6, healthText, dotColor, colors.black, self.width - 28)
    self:writeAt(2, 7, "Текущая задача:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 7, taskLabel, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 8, "Task ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 8, turtle.taskId or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 9, "Состояние задачи:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 9, turtle.taskState or "—", colors.white, colors.black, self.width - 28)

    local progress = type(turtle.progress) == "number" and string.format("%.1f%%", turtle.progress) or "не задан"
    self:writeAt(2, 10, "Прогресс:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 10, progress, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 11, "Отчёт черепахи:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 11, turtle.statusText or "—", colors.white, colors.black, self.width - 28)

    self:writeAt(2, 13, "Последние координаты GPS:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 13, positionText(turtle.position), colors.white, colors.black, self.width - 33)
    self:writeAt(2, 14, "Источник позиции:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 14, turtle.positionSource or "неизвестен", colors.white, colors.black, self.width - 33)
    self:writeAt(2, 15, "Направление:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 15, turtle.heading or "—", colors.white, colors.black, self.width - 33)

    local lastPongAge = turtle.lastPongAt and Utils.formatAge(now - turtle.lastPongAt) or "ещё не отвечала"
    local lastTelemetryAge = turtle.lastTelemetryAt and Utils.formatAge(now - turtle.lastTelemetryAt) or "ещё не отправляла"
    self:writeAt(2, 17, "Последний Ping:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 17, lastPongAge, colors.white, colors.black, self.width - 33)
    self:writeAt(2, 18, "Последняя телеметрия:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 18, lastTelemetryAge, colors.white, colors.black, self.width - 33)

    local returnText = turtle.canReturnHome == false and "НЕТ — черепаха сообщила об ошибке" or "Да / неизвестно"
    local returnColor = turtle.canReturnHome == false and colors.red or colors.lime
    self:writeAt(2, 20, "Может вернуться домой:", colors.lightGray, colors.black, 30)
    self:writeAt(32, 20, returnText, returnColor, colors.black, self.width - 33)

    if turtle.fuel ~= nil then
        local fuelText = tostring(turtle.fuel)
        if turtle.fuelLimit then fuelText = fuelText .. " / " .. tostring(turtle.fuelLimit) end
        self:writeAt(2, 21, "Топливо:", colors.lightGray, colors.black, 30)
        self:writeAt(32, 21, fuelText, colors.white, colors.black, self.width - 33)
    end
end

function Dashboard:drawTaskList()
    local tasks = self.taskInstances:getAll()
    self:writeAt(2, 4, "Поставленные задачи: " .. tostring(#tasks), colors.white, colors.black, math.max(1, self.width - 25))
    self:writeAt(math.max(1, self.width - 22), 4, "+ СОЗДАТЬ", colors.lime, colors.black, 20)

    local labelWidth = math.max(14, math.floor(self.width * 0.20))
    local argsWidth = math.max(18, math.floor(self.width * 0.32))
    local workersWidth = 9
    local labelX = 2
    local argsX = labelX + labelWidth + 1
    local workersX = argsX + argsWidth + 1
    local statusX = workersX + workersWidth + 1
    local statusWidth = math.max(1, self.width - statusX + 1)

    self:fillRow(5, colors.gray)
    self:writeAt(labelX, 5, "Задача / label", colors.white, colors.gray, labelWidth)
    self:writeAt(argsX, 5, "Введённые аргументы", colors.white, colors.gray, argsWidth)
    self:writeAt(workersX, 5, "Роботы", colors.white, colors.gray, workersWidth)
    self:writeAt(statusX, 5, "Статус от исполнителей", colors.white, colors.gray, statusWidth)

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
        self:writeAt(3, 7, "Поставленных задач пока нет.", colors.lightGray, colors.black, self.width - 4)
        self:writeAt(3, 8, "Нажмите + СОЗДАТЬ и выберите шаблон из GitHub tasks.json.", colors.lightGray, colors.black, self.width - 4)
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

    self:writeAt(2, 4, "< НАЗАД", colors.cyan, colors.black, 12)
    self:writeAt(16, 4, task.label, colors.white, colors.black, self.width - 17)
    self:writeAt(2, 6, "Task instance ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 6, task.id, colors.white, colors.black, self.width - 28)
    self:writeAt(2, 7, "Шаблон ID:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 7, task.definitionId or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 8, "Описание:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 8, task.description or "—", colors.white, colors.black, self.width - 28)
    self:writeAt(2, 9, "Статус:", colors.lightGray, colors.black, 24)
    self:writeAt(27, 9, summary or task.statusText or task.state or "Ожидает исполнителя", colors.white, colors.black, self.width - 28)

    self:writeAt(2, 11, "Введённые аргументы:", colors.lightGray, colors.black, self.width - 4)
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
    self:writeAt(2, workersY, "Исполнители: " .. tostring(#workers), colors.white, colors.black, self.width - 4)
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
    self:writeAt(2, 5, "Карта флота", colors.white, colors.black, self.width - 4)
    self:writeAt(2, 7, "Эта вкладка зарезервирована.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 8, "Позже здесь появится план базы, GPS-координаты и маршруты.", colors.lightGray, colors.black, self.width - 4)
    self:writeAt(2, 10, "Сейчас сервер сохраняет последние координаты каждой черепахи.", colors.lightGray, colors.black, self.width - 4)
end

function Dashboard:draw()
    if not self.monitor then return end
    self:updateSize()
    self.monitor.setBackgroundColor(colors.black)
    self.monitor.setTextColor(colors.white)
    self.monitor.clear()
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
            self.taskInstances:createFromTerminal()
            term.clear()
            term.setCursorPos(1, 1)
            print("CC_RobotNet Server")
            print("Создание задачи завершено. Управление продолжится на мониторе.")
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
        print("Attach one contiguous Advanced Monitor wall (3x2 recommended).")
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
