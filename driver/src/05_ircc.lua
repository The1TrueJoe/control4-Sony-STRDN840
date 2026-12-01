-- Sony IRCC (IR-over-IP) -- power status and remote-button emulation.
-- Confirmed working with zero authentication; see PROTOCOL.md #2/#3.

local function SendIRCC(code, cb)
	SoapCall(HTTP_PORT, IRCC_PATH, IRCC_SERVICE, 'X_SendIRCC',
		'<IRCCCode>' .. code .. '</IRCCCode>',
		function(ok, body, err)
			if (cb) then cb(ok, err) end
		end)
end

local function UsesNetwork()
	return CONTROL_METHOD ~= 'IR'
end

local function UsesIR()
	return CONTROL_METHOD ~= 'Network'
end

-- Out of the IR emitter on IR_BINDING. Fire-and-forget: IR has no reply.
local function SendIRByName(name)
	local id = IR_CODE_IDS[name]
	if (not id) then
		Log('SendIRByName: no IR code ' .. tostring(name))
		return false
	end
	DebugLog('SendIR ' .. name .. ' (' .. id .. ')')
	C4:SendIR(IR_BINDING, id)
	return true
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

-- A remote button, over IR in IR mode, otherwise over the network (IRCC).
local function SendButton(name, cb)
	if (CONTROL_METHOD == 'IR') then
		local ok = SendIRByName(name)
		if (cb) then cb(ok, (not ok) and 'no IR code' or nil) end
		return
	end
	SendIRCCByName(name, cb)
end

-- IR mode can't read power back, so the believed state survives restarts.
local function RememberPower(isOn)
	LAST_KNOWN_POWER = isOn
	SafeCall(function() C4:PersistSetValue('IR_POWER', isOn and 'on' or 'off') end)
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
--
-- IR mode has no status to query, so it toggles against the believed state
-- (assumed off until the driver has switched it once). Network + IR asks the
-- network first and toggles by IR, which also reaches a receiver whose
-- network interface is off in full standby.
local function SetPower(desiredOn, cb)
	if (CONTROL_METHOD == 'IR') then
		if (LAST_KNOWN_POWER ~= desiredOn) then
			SendIRByName('POWER_TOGGLE')
		end
		RememberPower(desiredOn)
		if (cb) then cb(true, nil) end
		return
	end
	GetPowerStatus(function(isOn, err)
		if (isOn == desiredOn) then
			DebugLog('SetPower: already ' .. (desiredOn and 'ON' or 'OFF'))
			if (cb) then cb(true, nil) end
			return
		end
		if (CONTROL_METHOD == 'Network + IR') then
			SendIRByName('POWER_TOGGLE')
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

-- press(code) sends one FUNCTION_PLUS/MINUS press; IRCC unless given.
local function StepFrom(fromName, targetName, cb, press)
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
		local function nextPress()
			remaining = remaining - 1
			INPUT_STEP_TIMER = C4:SetTimer(400, pressOne)
		end
		if (press) then
			press(code)
			nextPress()
		else
			SendIRCCByName(code, nextPress)
		end
	end
	pressOne()
end

-- Closed-loop input switch. Reads the receiver's ACTUAL current input from
-- AVTransport right before stepping (unauthenticated, no CERS -- see
-- 04b_avtransport.lua), so the step count is computed from where the receiver
-- really is, not from a cached guess that the physical remote could have
-- invalidated. Falls back to LAST_KNOWN_INPUT, then 'BD', only if that live
-- read fails.
--
-- Two targets aren't stops on the ring: 'TUNER' is whichever band is already
-- selected (FM, AM) or FM, and 'AirPlay' can't be stepped onto at all -- the
-- receiver switches to it itself when a stream starts -- so it succeeds
-- without pressing anything.
local function IrPress(code)
	SendIRByName(code)
end

-- One discrete IR button. Not pressed again when the receiver is (or is
-- believed to be) there already: TUNER pressed on the tuner may change band.
local function SelectByIR(targetName, current)
	local landed = targetName
	if (targetName == 'TUNER') then
		landed = (current == 'AM') and 'AM' or 'FM'
		if (current == 'FM' or current == 'AM') then
			return landed
		end
	elseif (current == targetName) then
		return landed
	end
	SendIRByName(IR_INPUT_CODES[targetName])
	return landed
end

-- Pure IR can't read the current input, so for an input without its own
-- button it first presses the discrete button nearest on the ring (a known
-- position, whatever the physical remote did), then steps from there.
local IR_ANCHOR_SETTLE_MS = 1500
local function StepToInputByIR(targetName, cb)
	local anchor, best = nil, nil
	for name, _ in pairs(IR_INPUT_CODES) do
		if (name ~= 'TUNER') then
			local _, n = PlanSteps(name, targetName)
			if (n ~= nil and (best == nil or n < best)) then
				anchor, best = name, n
			end
		end
	end
	if (not anchor) then
		if (cb) then cb(false, 'unknown input name') end
		return
	end
	SendIRByName(IR_INPUT_CODES[anchor])
	INPUT_STEP_TIMER = C4:SetTimer(IR_ANCHOR_SETTLE_MS, function()
		INPUT_STEP_TIMER = nil
		StepFrom(anchor, targetName, cb, IrPress)
	end)
end

local function StepToInput(targetName, cb)
	if (targetName == 'AirPlay') then
		if (cb) then cb(true, nil) end
		return
	end
	if (CONTROL_METHOD == 'IR') then
		if (IR_INPUT_CODES[targetName]) then
			LAST_KNOWN_INPUT = SelectByIR(targetName, LAST_KNOWN_INPUT)
			if (cb) then cb(true, nil) end
		else
			StepToInputByIR(targetName, cb)
		end
		return
	end
	GetCurrentInput(function(cur, err)
		local fromName = cur or LAST_KNOWN_INPUT or 'BD'
		if (cur ~= nil) then
			LAST_KNOWN_INPUT = cur
		else
			Log('StepToInput: live current-input read failed (' .. tostring(err) ..
				'), stepping from ' .. tostring(fromName))
		end
		if (CONTROL_METHOD == 'Network + IR' and IR_INPUT_CODES[targetName]) then
			LAST_KNOWN_INPUT = SelectByIR(targetName, fromName)
			if (cb) then cb(true, nil) end
			return
		end
		local target = targetName
		if (target == 'TUNER') then
			target = (fromName == 'AM') and 'AM' or 'FM'
		end
		StepFrom(fromName, target, cb)
	end)
end
