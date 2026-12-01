-- Periodic status polling for power and current input -- neither has a push-
-- event mechanism on this receiver (no GENA-equivalent for IRCC or CERS), so
-- these are the only things still on a timer. Volume/mute are event-driven
-- via GENA (see 08_gena.lua) and are only polled here as a fallback when no
-- active subscription exists, so state can't go stale forever if eventing
-- breaks (subscription failure, receiver reboot, etc).

local function PollOnce()
	if (not GENA_SID) then
		GetVolume(function(vol, err)
			if (vol ~= nil and vol ~= LAST_KNOWN_VOLUME) then
				LAST_KNOWN_VOLUME = vol
				NotifyVolumeChanged(vol)
			end
		end)
		GetMute(function(muteOn, err)
			if (muteOn ~= nil and muteOn ~= LAST_KNOWN_MUTE) then
				LAST_KNOWN_MUTE = muteOn
				NotifyMuteChanged(muteOn)
			end
		end)
	end

	GetPowerStatus(function(isOn, err)
		if (isOn == nil) then
			Log('PollOnce: GetPowerStatus request failed (' .. tostring(err) .. ') -- check Receiver IP Address / network reachability')
			return
		end
		UpdateDriverProperty('Power Status', isOn and 'On' or 'Off')
		if (isOn ~= LAST_KNOWN_POWER) then
			LAST_KNOWN_POWER = isOn
			NotifyPowerChanged(isOn)
		end
	end)

	-- Current input comes from AVTransport (unauthenticated, no CERS -- see
	-- 04b_avtransport.lua). This keeps LAST_KNOWN_INPUT continuously accurate,
	-- so it also catches input changes made from the receiver's own remote,
	-- not just ones this driver commanded.
	GetCurrentInput(function(inputName, err)
		if (inputName ~= nil and inputName ~= LAST_KNOWN_INPUT) then
			LAST_KNOWN_INPUT = inputName
			UpdateDriverProperty('Current Input', inputName)
			NotifyInputChanged(inputName)
		end
	end)
end

local function StartPolling()
	if (STATUS_POLL_TIMER) then
		STATUS_POLL_TIMER:Cancel()
		STATUS_POLL_TIMER = nil
	end
	if (not UsesNetwork()) then
		return
	end
	if (ResolveIpAddress() == nil) then
		Log('StartPolling: no receiver address available yet, not starting (set the Receiver IP Address property)')
		return
	end
	STATUS_POLL_TIMER = C4:SetTimer(STATUS_POLL_INTERVAL_MS, function(timer, skips)
		PollOnce()
	end, true)
	PollOnce()
end

local function StopPolling()
	if (STATUS_POLL_TIMER) then
		STATUS_POLL_TIMER:Cancel()
		STATUS_POLL_TIMER = nil
	end
end
