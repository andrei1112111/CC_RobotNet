local localConfig = {}
local localConfigPath = "/CC_RobotNet/hub/local_config.lua"

if fs.exists(localConfigPath) then
    local ok, value = pcall(dofile, localConfigPath)
    if ok and type(value) == "table" then
        localConfig = value
    end
end

local owner = localConfig.owner or "andrei1112111"
local repo = localConfig.repo or "CC_RobotNet"
local branch = localConfig.branch or "main"
local defaultUrl = "https://raw.githubusercontent.com/" .. owner .. "/" .. repo .. "/" .. branch .. "/tasks.json"

return {
    protocol = "CC_RobotNet",

    tasksUrl = localConfig.tasksUrl or defaultUrl,
    catalogRefreshSeconds = 300,

    githubBaseUrl = "https://raw.githubusercontent.com/" .. owner .. "/" .. repo .. "/" .. branch,

    pingIntervalSeconds = 10,
    offlineAfterSeconds = 1000,

    monitorTextScale = 0.5,
    dashboardRefreshSeconds = 1,

    dataDirectory = "/CC_RobotNet/data",
    stateFile = "/CC_RobotNet/data/server-state.db",
    saveIntervalSeconds = 10,

    serverName = "CC_RobotNet Hub",

    -- Fuel service.
    fuelTakeLimit = 100,      -- max coal a turtle may take per refuel trip
    fuelLowMultiplier = 3,    -- refuel when fuel < multiplier * distance to the nearest chest
    fuelRefillThreshold = 1,  -- chest counts as empty for refill tasks when < threshold * fuelTakeLimit
    refuelSuccessFactor = 2,  -- refuel is successful when gained >= factor * fuel spent on the trip
    schedulerTickSeconds = 5,
    reviewerScanDelaySeconds = 30,
    reviewerScanIntervalSeconds = 10
}
