-- Top-level DriverWorks lifecycle callbacks.

function OnDriverInit(driverInitType)
	Log('OnDriverInit (' .. tostring(driverInitType) .. '), version ' .. DRIVER_VERSION)
	DRIVER_DESTROYING = false
	LATE_INIT_DONE = false
	CERS_REGISTERED = false
	CERS_REGISTER_IN_PROGRESS = false
	LAST_KNOWN_POWER = nil
	LAST_KNOWN_VOLUME = nil
	LAST_KNOWN_MUTE = nil
	LAST_KNOWN_INPUT = nil
	GENA_SID = nil
	GENA_SERVER_ACTIVE = false
	GENA_SERVER_REQUESTED = false
	GENA_NOTIFY_BUFFERS = {}

	UpdateDriverProperty('Driver Version', DRIVER_VERSION)
end

function OnDriverLateInit(driverInitType)
	for name, _ in pairs(Properties or {}) do
		ApplyProperty(name)
	end
	Log('OnDriverLateInit: Receiver IP Address = "' .. tostring(IP_ADDRESS) .. '"' ..
		(IP_ADDRESS == '' and ' (BLANK -- set this property or nothing will work)' or ''))
	-- CERS_REGISTERED is self-healing (see 06_cers.lua CersGetCurrentInput) --
	-- the first poll after startup will confirm it either way.
	-- Populate the device ID up front so it is visible and copyable in
	-- Composer before anyone tries to register, not only as a side effect of
	-- clicking Register. StartPolling's immediate PollOnce then re-checks the
	-- real registration state against the receiver, so a pairing that is
	-- still valid reports itself without any manual step.
	EnsureCersDeviceId()
	if (CONTROL_METHOD == 'IR') then
		local remembered = SafeCall(function() return C4:PersistGetValue('IR_POWER') end)
		LAST_KNOWN_POWER = (remembered == 'on')
	end
	LATE_INIT_DONE = true
	ApplyControlMethod()
end

-- Teardown must not start any new network I/O; see the DRIVER_DESTROYING
-- guard in 03_http.lua. Set the flag first so anything still in flight that
-- tries to chain another request stops here, then release resources.
function OnDriverDestroyed(driverInitType)
	DRIVER_DESTROYING = true
	CancelAllTransfers()
	StopPolling()
	StopGenaServer(true)
	StopVolumeRamp()
	if (INPUT_STEP_TIMER) then
		INPUT_STEP_TIMER:Cancel()
		INPUT_STEP_TIMER = nil
	end
end

-- Confirmed via the official ExecuteCommand doc (docs-driverworks-api,
-- 5_director_command/_1-ExecuteCommand.md): actions triggered from
-- Composer's Actions tab arrive as strCommand == "LUA_ACTION" with the
-- actual action identifier in tParams.ACTION -- NOT as strCommand equal to
-- the <command> value directly. Unwrap that here so both actions
-- (REGISTER_WITH_RECEIVER, REFRESH_STATUS) work regardless of which calling
-- convention actually applies.
function ExecuteCommand(strCommand, tParams)
	if (DRIVER_DESTROYING) then
		return
	end

	local action = strCommand
	if (strCommand == 'LUA_ACTION' and tParams ~= nil and tParams.ACTION ~= nil) then
		action = tParams.ACTION
	end
	Log('ExecuteCommand: strCommand=' .. tostring(strCommand) .. ' action=' .. tostring(action))

	if (action == 'REGISTER_WITH_RECEIVER') then
		CersRegister()
	elseif (action == 'REFRESH_STATUS') then
		PollOnce()
	elseif (action == 'DUMP_COMMAND_LIST') then
		CersDumpCommandList()
	else
		Log('ExecuteCommand: unhandled action ' .. tostring(action))
	end
end
