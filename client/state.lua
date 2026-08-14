--[[
    lwk_music - local player / vehicle state

    A single poll thread tracks which vehicle the player is in and whether they are
    driving it, and fires events when that changes. Everything else (widget visibility,
    control permissions, the panel's read-only mode) is derived from this rather than
    each file running its own GetVehiclePedIsIn poll.
]]

Music = Music or {}

Music.vehicle = 0        -- vehicle the player is sitting in, 0 if on foot
Music.isDriver = false   -- true only in seat -1 of Music.vehicle
Music.panelOpen = false  -- full panel visible (owned by client/radio.lua)
Music.widgetEditing = false -- widget move mode: the card is draggable and holds the cursor

--- Fired when the player enters or leaves a vehicle, or changes seat.
--- Handlers: (vehicle, isDriver, previousVehicle)
local VEHICLE_CHANGED = 'lwk_music:vehicleChanged'

function OnVehicleChanged(handler)
    AddEventHandler(VEHICLE_CHANGED, handler)
end

--- Can the local player issue control commands for the stereo they are near?
--- The server re-checks this; this only decides how the UI is drawn.
function CanControlStereo()
    if Music.vehicle == 0 then return false end
    if not IsVehicleAllowed(Music.vehicle) then return false end
    if Config.driverOnly then return Music.isDriver end
    return true
end

CreateThread(function()
    -- 250 ms is well under the time it takes to actually get in a car, and the
    -- widget's entry animation covers the rest.
    local INTERVAL = 250

    while true do
        local ped = PlayerPedId()
        local veh = GetVehiclePedIsIn(ped, false)

        if veh ~= 0 and not IsVehicleAllowed(veh) then
            -- Sitting in a bicycle or a plane: treat it as being on foot so the
            -- widget and panel never offer a stereo that cannot exist.
            veh = 0
        end

        local driver = veh ~= 0 and GetPedInVehicleSeat(veh, -1) == ped

        if veh ~= Music.vehicle or driver ~= Music.isDriver then
            local previous = Music.vehicle
            Music.vehicle = veh
            Music.isDriver = driver
            MusicDebug('vehicle changed: %s (driver=%s)', veh, tostring(driver))
            TriggerEvent(VEHICLE_CHANGED, veh, driver, previous)
        end

        Wait(INTERVAL)
    end
end)
