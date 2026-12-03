local CONFIG = dofile("/CC_RobotNet/hub/config.lua")
local Utils = dofile("/CC_RobotNet/hub/lib/utils.lua")
local Store = dofile("/CC_RobotNet/hub/lib/store.lua")
local TaskCatalog = dofile("/CC_RobotNet/hub/services/task_catalog.lua")
local CC_RobotNet = dofile("/CC_RobotNet/hub/services/CC_RobotNet.lua")
local TaskInstances = dofile("/CC_RobotNet/hub/services/task_instances.lua")
local Dashboard = dofile("/CC_RobotNet/hub/ui/dashboard.lua")

local state = Store.load(CONFIG)
local store = Store.new(CONFIG, state)
local catalog = TaskCatalog.new(CONFIG, state)
local robotnet = CC_RobotNet.new(CONFIG, state, store)
local taskInstances = TaskInstances.new(CONFIG, state, catalog, store)
local dashboard = Dashboard.new(CONFIG, state, catalog, taskInstances, robotnet)

local function printBanner()
    term.clear()
    term.setCursorPos(1, 1)
    print("CC_RobotNet Server")
    print("Server computer ID: " .. tostring(os.getComputerID()))
    print("Rednet protocol: " .. CONFIG.protocol)
    print("Task catalogue: " .. CONFIG.tasksUrl)
    print("Turtles known: " .. tostring((function()
        local count = 0
        for _ in pairs(state.turtles) do count = count + 1 end
        return count
    end)()))
    print("")
end

local ok, err = pcall(function()
    printBanner()
    robotnet:openNetwork()

    -- Prime the catalogue before the dashboard's first draw. If the network is
    -- unavailable the last saved valid catalogue remains in use.
    local refreshed, refreshError = catalog:refresh()
    if not refreshed then
        printError("[catalog] Using cached catalogue: " .. tostring(refreshError))
    end

    store:save()
    print("[server] Running. Press Ctrl+T to terminate.")

    parallel.waitForAny(
        function() robotnet:receiveLoop() end,
        function() robotnet:pingLoop() end,
        function() catalog:refreshLoop() end,
        function() robotnet:saveLoop() end,
        function() dashboard:runLoop() end
    )
end)

if not ok then
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    printError("CC_RobotNet Server stopped:")
    printError(tostring(err))
    print("Check /CC_RobotNet/hub/config.lua and attached peripherals.")
end
