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
        pingCounter = 0,
        chests = {},
        chestLocks = {},
        reviewers = {},
        systemTasks = {},
        nextSystemTaskNumber = 1,
        nextChestNumber = 1
    }
end

function Store.load(config)
    fs.makeDir(config.dataDirectory)

    -- Recover a save that was interrupted mid-replace (see writeState).
    local backupPath = config.stateFile .. ".bak"
    local tempPath = config.stateFile .. ".tmp"
    if not fs.exists(config.stateFile) and fs.exists(backupPath) then
        pcall(fs.move, backupPath, config.stateFile)
    end
    if fs.exists(tempPath) then fs.delete(tempPath) end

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
    if type(state.chests) ~= "table" then state.chests = {} end
    if type(state.chestLocks) ~= "table" then state.chestLocks = {} end
    if type(state.reviewers) ~= "table" then state.reviewers = {} end
    if type(state.systemTasks) ~= "table" then state.systemTasks = {} end
    if type(state.nextSystemTaskNumber) ~= "number" or state.nextSystemTaskNumber < 1 then
        state.nextSystemTaskNumber = 1
    end
    if type(state.nextChestNumber) ~= "number" or state.nextChestNumber < 1 then
        state.nextChestNumber = 1
    end

    return state
end

local function writeState(config, state)
    local function remove(path)
        if fs.exists(path) then fs.delete(path) end
    end

    local ok, err = pcall(function()
        fs.makeDir(config.dataDirectory)

        local tempPath = config.stateFile .. ".tmp"
        local backupPath = config.stateFile .. ".bak"

        -- Serialize before touching the real file: if this fails the previous
        -- state stays intact.
        local serialized = textutils.serialize(state)

        local handle, openErr = fs.open(tempPath, "w")
        if not handle then error(openErr or "Cannot open temp state file", 0) end
        handle.write(serialized)
        handle.close()

        -- fs.move refuses to overwrite an existing file, so park the current
        -- file aside first. The backup also lets Store.load recover if the
        -- computer stops between the two moves.
        if fs.exists(config.stateFile) then
            remove(backupPath)
            local backedUp = pcall(fs.move, config.stateFile, backupPath)
            if not backedUp then error("Cannot back up state file", 0) end
        end

        local moved, moveErr = pcall(fs.move, tempPath, config.stateFile)
        if not moved then
            -- Roll back to the previous state before reporting the failure.
            pcall(fs.move, backupPath, config.stateFile)
            error(moveErr or "Cannot move temp state into place", 0)
        end

        remove(backupPath)
        remove(tempPath)
        return true
    end)

    if not ok then
        return false, err
    end
    return true
end

function Store.new(config, state)
    return setmetatable({ config = config, state = state }, Store)
end

function Store:save()
    return writeState(self.config, self.state)
end

return Store
