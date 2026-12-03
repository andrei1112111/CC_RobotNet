-- CC_RobotNet turtle installer.
-- Downloads the requested worker role and reboots into it.
-- Usage: wget run <this file> [role]
-- role: boot_worker (default) | goTo_worker | supply_worker

local OWNER = "andrei1112111"
local REPO = "CC_RobotNet"
local BRANCH = "main"
local BASE = "https://raw.githubusercontent.com/" .. OWNER .. "/" .. REPO .. "/" .. BRANCH .. "/"

local args = { ... }
local role = args[1] or "boot_worker"

local FILES = {
    boot_worker = { "turtle/boot_worker/startup.lua" },
    goTo_worker = { "turtle/goTo_worker/startup.lua" },
    supply_worker = { "turtle/supply_worker/startup.lua" }
}

if not FILES[role] then
    printError("Unknown role: " .. tostring(role))
    return
end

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
print("CC_RobotNet installer")
print("Role: " .. role)

local destination = "/" .. role
fs.makeDir(destination)

for _, relative in ipairs(FILES[role]) do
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
startup.writeLine("-- CC_RobotNet " .. role)
startup.writeLine("shell.run(\"/" .. role .. "/startup.lua\")")
startup.close()

print("Installed. Rebooting...")
sleep(1)
os.reboot()
