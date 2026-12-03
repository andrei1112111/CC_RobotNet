-- CC_RobotNet chest reviewer installer.
-- Usage: wget run <this file>

local OWNER = "andrei1112111"
local REPO = "CC_RobotNet"
local BRANCH = "main"
local BASE = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/"

local FILES = { "chest_reviewer/startup.lua" }

local function getText(url)
    local response, err = http.get({
        url = url,
        headers = { ["User-Agent"] = "CC_RobotNet" },
        timeout = 20
    })
    if not response then return nil, err or "HTTP request failed" end
    local code = response.getResponseCode and response.getResponseCode() or 200
    local body = response.readAll()
    response.close()
    if code < 200 or code >= 300 then return nil, "HTTP " .. tostring(code) end
    return body
end

term.clear()
term.setCursorPos(1, 1)
print("CC_RobotNet chest reviewer installer")

local destination = "/chest_reviewer"
fs.makeDir(destination)

for _, relative in ipairs(FILES) do
    local name = fs.getName(relative)
    write("Downloading " .. name .. " ... ")
    local body, err = getText(BASE .. relative)
    if not body then
        print("FAILED")
        printError(tostring(err))
        return
    end
    local handle = fs.open(destination .. "/" .. name, "w")
    handle.write(body)
    handle.close()
    print("OK")
end

local startup = fs.open("/startup.lua", "w")
startup.writeLine("-- CC_RobotNet chest_reviewer")
startup.writeLine("shell.run(\"/chest_reviewer/startup.lua\")")
startup.close()

print("Installed. Rebooting...")
sleep(1)
os.reboot()
