local Floppy = {}
Floppy.__index = Floppy

function Floppy.new(config)
    return setmetatable({ config = config }, Floppy)
end

function Floppy:getDrive()
    local drive, side = peripheral.find("drive")
    return drive, side
end

function Floppy:status()
    local drive = self:getDrive()
    if not drive then return "no_drive", "No disk drive attached" end
    if not drive.isDiskPresent() then return "no_disk", "No floppy disk in the drive" end
    return "ready"
end

-- Write a startup.lua to the floppy that downloads and runs the installer.
-- kind: "turtle" (boot_worker) or "chest_reviewer".
function Floppy:write(kind)
    local drive = self:getDrive()
    if not drive then return false, "No disk drive attached" end
    if not drive.isDiskPresent() then return false, "No floppy disk in the drive" end

    local url
    if kind == "chest_reviewer" then
        url = self.config.githubBaseUrl .. "/chest_reviewer/install.lua"
    else
        url = self.config.githubBaseUrl .. "/turtle/install.lua"
    end

    local mount = drive.getMountPath()
    local handle = fs.open(mount .. "/startup.lua", "w")
    if not handle then return false, "Cannot write to the floppy" end
    handle.writeLine("-- CC_RobotNet installer floppy")
    handle.writeLine("shell.run(\"wget run " .. url .. "\")")
    handle.close()
    return true
end

-- Startup helper: write the turtle installer to an EMPTY floppy only,
-- so an already used disk is never overwritten automatically.
function Floppy:writeIfReady(kind)
    local status = self:status()
    if status ~= "ready" then return false, status end
    local drive = self:getDrive()
    local mount = drive.getMountPath()
    if fs.exists(mount .. "/startup.lua") then return false, "has_data" end
    return self:write(kind)
end

return Floppy
