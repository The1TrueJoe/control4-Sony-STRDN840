-- Sony IRCC (IR-over-IP) -- power status and remote-button emulation.
-- Confirmed working with zero authentication; see PROTOCOL.md #2/#3.

local function SendIRCC(code, cb)
	SoapCall(HTTP_PORT, IRCC_PATH, IRCC_SERVICE, 'X_SendIRCC',
		'<IRCCCode>' .. code .. '</IRCCCode>',
		function(ok, body, err)
			if (cb) then cb(ok, err) end
		end)
end

local function SendIRCCByName(name, cb)
	local code = IRCC_CODES[name]
	if (not code) then
		DebugLog('SendIRCCByName: unknown code ' .. tostring(name))
		if (cb) then cb(false, 'unknown IRCC code: ' .. tostring(name)) end
		return
	end
	SendIRCC(code, cb)
end

-- CurrentStatus meaning is not fully confirmed yet (see PROTOCOL.md "Open
-- questions"). 801 has been observed live while the receiver was powered on;
-- everything else is treated as OFF/standby/unknown until verified.
local function GetPowerStatus(cb)
	SoapCall(HTTP_PORT, IRCC_PATH, IRCC_SERVICE, 'X_GetStatus',
		'<CategoryCode>' .. IRCC_CATEGORY_CODE .. '</CategoryCode>',
		function(ok, body, err)
			if (not ok) then
				-- Request failed outright -- most likely means the receiver is
				-- fully powered down and its network interface is off too
				-- (Network Standby disabled). Treat as OFF, not "unknown",
				-- so the ON command path still fires the power-toggle IRCC.
				if (cb) then cb(false, err) end
				return
			end
			local status = ExtractXmlTag(body, 'CurrentStatus')
			local isOn = (status == '801')
			if (cb) then cb(isOn, nil) end
		end)
end

-- Discrete ON/OFF over a toggle-only IR command: query current state first,
-- only press the toggle if it doesn't already match the desired state.
local function SetPower(desiredOn, cb)
	GetPowerStatus(function(isOn, err)
		if (isOn == desiredOn) then
			DebugLog('SetPower: already ' .. (desiredOn and 'ON' or 'OFF'))
			if (cb) then cb(true, nil) end
			return
		end
		SendIRCCByName('POWER_TOGGLE', function(ok, sendErr)
			if (cb) then cb(ok, sendErr) end
		end)
	end)
end

-- Wrap-aware step planner over the circular INPUT_ORDER cycle: returns the
-- IRCC code and press count for the SHORTER direction around the ring. There
-- is no discrete "select input" command on this receiver -- confirmed live,
-- the network IRCC service rejects discrete input codes with UPnP error 802
-- (see PROTOCOL.md "Input control") -- so STR_FunctionPlus/Minus stepping is
-- the only way to switch inputs, and doing the shorter way around a 13-stop
-- ring matters (e.g. BD -> SEN is one FunctionMinus, not twelve FunctionPlus).
local function PlanSteps(fromName, targetName)
	local fromIdx, toIdx = nil, nil
	for i, name in ipairs(INPUT_ORDER) do
		if (name == fromName) then fromIdx = i end
		if (name == targetName) then toIdx = i end
	end
	if (not fromIdx or not toIdx) then
		return nil, nil
	end
	local n = #INPUT_ORDER
	local fwd = (toIdx - fromIdx) % n -- FunctionPlus presses
	local bwd = (fromIdx - toIdx) % n -- FunctionMinus presses
	if (fwd <= bwd) then
		return 'FUNCTION_PLUS', fwd
	end
	return 'FUNCTION_MINUS', bwd
end

local function StepFrom(fromName, targetName, cb)
	if (INPUT_STEP_TIMER) then
		INPUT_STEP_TIMER:Cancel()
		INPUT_STEP_TIMER = nil
	end

	local code, count = PlanSteps(fromName, targetName)
	if (code == nil) then
		DebugLog('StepFrom: unknown input name(s): ' .. tostring(fromName) .. ' -> ' .. tostring(targetName))
		if (cb) then cb(false, 'unknown input name') end
		return
	end
	if (count == 0) then
		LAST_KNOWN_INPUT = targetName
		if (cb) then cb(true, nil) end
		return
	end

	local remaining = count
	local function pressOne()
		if (remaining <= 0) then
			INPUT_STEP_TIMER = nil
			LAST_KNOWN_INPUT = targetName
			if (cb) then cb(true, nil) end
			return
		end
		SendIRCCByName(code, function()
			remaining = remaining - 1
			INPUT_STEP_TIMER = C4:SetTimer(400, pressOne)
		end)
	end
	pressOne()
end

-- Closed-loop input switch. Reads the receiver's ACTUAL current input from
-- AVTransport right before stepping (unauthenticated, no CERS -- see
-- 04b_avtransport.lua), so the step count is computed from where the receiver
-- really is, not from a cached guess that the physical remote could have
-- invalidated. Falls back to LAST_KNOWN_INPUT, then 'BD', only if that live
-- read fails.
local function StepToInput(targetName, cb)
	GetCurrentInput(function(cur, err)
		local fromName = cur or LAST_KNOWN_INPUT or 'BD'
		if (cur ~= nil) then
			LAST_KNOWN_INPUT = cur
		else
			Log('StepToInput: live current-input read failed (' .. tostring(err) ..
				'), stepping from ' .. tostring(fromName))
		end
		StepFrom(fromName, targetName, cb)
	end)
end
