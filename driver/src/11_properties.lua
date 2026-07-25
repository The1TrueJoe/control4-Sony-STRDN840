-- Composer property change handling.

local function ApplyProperty(name)
	local value = (Properties and Properties[name]) or ''

	if (name == 'Driver Version') then
		UpdateDriverProperty('Driver Version', DRIVER_VERSION)
	elseif (name == 'Receiver IP Address') then
		IP_ADDRESS = Trim(value)
		StartPolling()
		GenaSubscribe()
	elseif (name == 'CERS Device Name') then
		CERS_DEVICE_NAME = Trim(value)
	elseif (name == 'CERS Device ID') then
		CERS_DEVICE_ID = Trim(value)
	elseif (name == 'Status Poll Interval (Seconds)') then
		STATUS_POLL_INTERVAL_MS = (tonumber(value) or 30) * 1000
		StartPolling()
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
