local Store = {}
Store.__index = Store

local function defaultState()
    return {
        schemaVersion = 2,
        turtles = {},
        taskCatalog = { version = 1, tasks = {} },
        taskInstances = {},
        nextTaskNumber = 1,
        catalogUpdatedAt = 0,
        catalogLastError = nil,
        pingCounter = 0
    }
end

function Store.load(config)
    fs.makeDir(config.dataDirectory)

    if not fs.exists(config.stateFile) then
        return defaultState()
    end

    local handle = fs.open(config.stateFile, "r")
    if not handle then
        return defaultState()
    end

    local contents = handle.readAll()
    handle.close()

    local ok, state = pcall(textutils.unserialize, contents)
    if not ok or type(state) ~= "table" then
        return defaultState()
    end

    -- Migrate state written by server 0.2.0 without discarding turtle data.
    state.schemaVersion = 2
    if type(state.turtles) ~= "table" then state.turtles = {} end
    if type(state.taskCatalog) ~= "table" then
        state.taskCatalog = { version = 1, tasks = {} }
    end
    if type(state.taskCatalog.tasks) ~= "table" then state.taskCatalog.tasks = {} end
    if type(state.taskInstances) ~= "table" then state.taskInstances = {} end
    if type(state.nextTaskNumber) ~= "number" or state.nextTaskNumber < 1 then
        state.nextTaskNumber = #state.taskInstances + 1
    end
    if type(state.catalogUpdatedAt) ~= "number" then state.catalogUpdatedAt = 0 end
    if type(state.pingCounter) ~= "number" then state.pingCounter = 0 end

    return state
end

function Store.save(config, state)
    fs.makeDir(config.dataDirectory)

    local tempPath = config.stateFile .. ".tmp"
    local handle, err = fs.open(tempPath, "w")
    if not handle then return false, err end

    local ok, serialized = pcall(textutils.serialize, state)
    if not ok then
        handle.close()
        if fs.exists(tempPath) then fs.delete(tempPath) end
        return false, serialized
    end

    handle.write(serialized)
    handle.close()

    if fs.exists(config.stateFile) then fs.delete(config.stateFile) end
    fs.move(tempPath, config.stateFile)
    return true
end

function Store.new(config, state)
    return setmetatable({ config = config, state = state }, Store)
end

function Store:save()
    return Store.save(self.config, self.state)
end

return Store
