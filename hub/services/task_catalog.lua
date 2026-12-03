local TaskCatalog = {}
TaskCatalog.__index = TaskCatalog

local SUPPORTED_ARGUMENT_TYPES = {
    numeric = true,
    string = true,
    boolean = true
}

local function validTask(task)
    if type(task) ~= "table" then return false end
    if type(task.id) ~= "string" or task.id == "" then return false end
    if type(task.label) ~= "string" or task.label == "" then return false end

    local description = task.discription
    if description == nil then description = task.description end
    if description ~= nil and type(description) ~= "string" then return false end

    if type(task.args) ~= "table" then return false end
    for name, argumentType in pairs(task.args) do
        if type(name) ~= "string" or name == "" then return false end
        if type(argumentType) ~= "string" or not SUPPORTED_ARGUMENT_TYPES[argumentType] then
            return false
        end
    end

    return true
end

local function normalizeCatalog(decoded)
    if type(decoded) ~= "table" or type(decoded.tasks) ~= "table" then
        return nil, "Catalog must contain a tasks array"
    end

    local tasks = {}
    local seen = {}

    for index, task in ipairs(decoded.tasks) do
        if not validTask(task) then
            return nil, "Invalid task definition at tasks[" .. tostring(index) .. "]"
        end
        if seen[task.id] then
            return nil, "Duplicate task id: " .. task.id
        end

        seen[task.id] = true
        local args = {}
        for name, argumentType in pairs(task.args) do
            args[name] = argumentType
        end

        tasks[#tasks + 1] = {
            id = task.id,
            label = task.label,
            -- Accept the user's `discription` spelling. `description` is also
            -- accepted as an alias for future compatibility.
            description = task.discription or task.description or "",
            args = args
        }
    end

    return { version = decoded.version or 1, tasks = tasks }
end

function TaskCatalog.new(config, state)
    return setmetatable({ config = config, state = state }, TaskCatalog)
end

function TaskCatalog:refresh()
    if not http or not http.get then
        self.state.catalogLastError = "HTTP API disabled"
        return false, self.state.catalogLastError
    end

    local response, requestError = http.get(self.config.tasksUrl, {
        ["User-Agent"] = "CC_RobotNet-Server"
    })

    if not response then
        self.state.catalogLastError = tostring(requestError or "HTTP request failed")
        return false, self.state.catalogLastError
    end

    local code, message = response.getResponseCode()
    local body = response.readAll()
    response.close()

    if code < 200 or code >= 300 then
        self.state.catalogLastError = "HTTP " .. tostring(code) .. " " .. tostring(message)
        return false, self.state.catalogLastError
    end

    local ok, decoded = pcall(textutils.unserializeJSON, body)
    if not ok then
        self.state.catalogLastError = "Invalid JSON: " .. tostring(decoded)
        return false, self.state.catalogLastError
    end

    local normalized, normalizeError = normalizeCatalog(decoded)
    if not normalized then
        self.state.catalogLastError = normalizeError
        return false, normalizeError
    end

    -- Task definitions are downloaded from GitHub. Created task instances and
    -- turtle telemetry live separately in the local server state.
    self.state.taskCatalog = normalized
    self.state.catalogUpdatedAt = os.epoch and (os.epoch("utc") / 1000) or os.clock()
    self.state.catalogLastError = nil
    return true
end

function TaskCatalog:refreshLoop()
    while true do
        sleep(self.config.catalogRefreshSeconds)
        local ok, err = self:refresh()
        if ok then
            print("[catalog] Loaded " .. tostring(#self.state.taskCatalog.tasks) .. " task definitions")
        else
            printError("[catalog] Refresh failed: " .. tostring(err))
        end
    end
end

function TaskCatalog:getTasks()
    return self.state.taskCatalog.tasks or {}
end

function TaskCatalog:getById(taskId)
    if type(taskId) ~= "string" then return nil end
    for _, task in ipairs(self:getTasks()) do
        if task.id == taskId then return task end
    end
    return nil
end

return TaskCatalog
