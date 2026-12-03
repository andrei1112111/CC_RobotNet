# CC_RobotNet

A CC:Tweaked fleet manager: one hub computer commands a fleet of turtles over
rednet. Turtles execute `goTo` tasks with GPS navigation, refuel from fuel
chests automatically, and supply workers carry items between chests.

## Install (hub computer)

```
wget run https://raw.githubusercontent.com/andrei1112111/CC_RobotNet/refs/heads/main/install.lua
```

The hub needs a modem and (recommended) a 3x3 advanced monitor wall.

## Setup overview

1. **Chests.** Place a *trapped chest* and put a turtle **on top of it**.
   Boot that turtle with a "chest reviewer" floppy (Service tab on the hub,
   or use the installer URL below). The reviewer registers the chest and
   reports its contents. Coal in the first slot marks it as a `fuel` chest;
   otherwise it becomes a `resources` chest. The type can be changed on the
   Chests tab.
2. **Workers.** Boot turtles with the "turtle installer" floppy (written
   automatically by the hub at startup when an empty floppy is in the drive).
   The boot worker connects, receives a REFORMAT command and reboots as a
   `goTo_worker` (or `supply_worker` when fuel service needs carriers).
3. **GPS.** Workers need 4+ GPS hosts to know their position.

## Direct installer URLs

- Worker boot: `wget run .../turtle/install.lua boot_worker`
- goTo worker: `wget run .../turtle/install.lua goTo_worker`
- Supply worker: `wget run .../turtle/install.lua supply_worker`
- Chest reviewer: `wget run .../chest_reviewer/install.lua`

## Task priorities

| Priority | Task |
|----------|------|
| 10 | Refill an empty/low fuel chest |
| 6  | User tasks (goTo / supply) |
| 3  | Distribute fuel evenly across fuel chests |

The scheduler takes workers off lower-priority work and reformats them when a
more important task appears. Interrupted user tasks restart from the beginning.

## Testing turtles without Minecraft

The turtle worker logic has end-to-end tests in the
[craftos-mcp](https://github.com/Akkiruk/craftos-mcp) CC:Tweaked emulator:

```sh
cd tests/craftos
npm install       # once
./run_tests.sh    # runs navigation and CANCEL scenarios on an emulated turtle
```

See [tests/craftos/README.md](tests/craftos/README.md) for what each test covers.

