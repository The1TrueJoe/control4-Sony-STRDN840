-- Composer property change handling.

-- Starts or stops the network side to match CONTROL_METHOD. IR mode reports
-- the believed power state, since nothing can be read back.
function ApplyControlMethod()
	if (UsesNetwork()) then
		StartGenaServer()
		StartPolling()
	else
		if (LAST_KNOWN_POWER == nil) then
			local remembered = SafeCall(function() return C4:PersistGetValue('IR_POWER') end)
			LAST_KNOWN_POWER = (remembered == 'on')
		end
		StopPolling()
		StopGenaServer(false)
		UpdateDriverProperty('Power Status', (LAST_KNOWN_POWER and 'On' or 'Off') .. ' (assumed, IR)')
		UpdateDriverProperty('Current Input', tostring(LAST_KNOWN_INPUT or 'Unknown') .. ' (assumed, IR)')
	end
end

local function ApplyProperty(name)
	local value = (Properties and Properties[name]) or ''

	if (name == 'Driver Version') then
		UpdateDriverProperty('Driver Version', DRIVER_VERSION)
	elseif (name == 'Control Method') then
		CONTROL_METHOD = (value ~= '') and value or 'Network'
		if (LATE_INIT_DONE) then
			ApplyControlMethod()
		end
	elseif (name == 'Receiver IP Address') then
		IP_ADDRESS = Trim(value)
		if (LATE_INIT_DONE) then
			StartPolling()
			GenaSubscribe()
		end
	elseif (name == 'CERS Device Name') then
		CERS_DEVICE_NAME = Trim(value)
	elseif (name == 'CERS Device ID') then
		CERS_DEVICE_ID = Trim(value)
	elseif (name == 'Status Poll Interval (Seconds)') then
		STATUS_POLL_INTERVAL_MS = (tonumber(value) or 30) * 1000
		if (LATE_INIT_DONE) then
			StartPolling()
		end
	elseif (name == 'Debug Mode') then
		DEBUGPRINT = (value == 'On')
	end
end

function OnPropertyChanged(strProperty)
	if (DRIVER_DESTROYING) then
		return
	end
	ApplyProperty(strProperty)
end
