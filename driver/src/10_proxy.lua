-- Receiver proxy command handling.
-- Command/notification names and signatures per snap-one/docs-driverworks-
-- proxyprotocol-receiver. Exact tParams key names sent by Control4 for
-- SET_INPUT/SET_OUTPUT_INPUT are documented only by display name ("Input
-- Binding ID"), not literal Lua key -- FindBindingId() below is deliberately
-- forgiving about that, and DumpParams() logs everything when Debug Mode is
-- on so the real key can be confirmed/fixed against a live Composer test.
-- Notify*() functions live in 07_notify.lua.

-- Looks for a numeric value in tParams under any of several plausible key
-- spellings (SDK docs describe params by display name, not literal Lua
-- table key). Tries exact candidates first, then falls back to any key
-- containing one of substrHints (excluding excludeHint, if given).
local function FindNumericParam(norm, candidates, substrHints, excludeHint)
	for _, key in ipairs(candidates) do
		if (norm[key] ~= nil) then
			return tonumber(norm[key])
		end
	end
	for key, value in pairs(norm) do
		local matches = false
		for _, hint in ipairs(substrHints) do
			if (string.find(key, hint)) then matches = true; break end
		end
		if (matches and (not excludeHint or not string.find(key, excludeHint))) then
			local n = tonumber(value)
			if (n) then return n end
		end
	end
	return nil
end

local function FindBindingId(tParams)
	return FindNumericParam(NormalizeParams(tParams),
		{ 'INPUT_BINDING_ID', 'INPUTBINDINGID', 'INPUT', 'BINDING_ID', 'BINDINGID' }, { 'INPUT' }, 'OUTPUT')
end

local function HandleSetInput(tParams)
	local bindingId = FindBindingId(tParams)
	local inputName = bindingId and INPUT_BINDING_TO_NAME[bindingId]
	if (not inputName) then
		DebugLog('SET_INPUT: could not resolve input binding id from params:')
		DumpParams(tParams)
		return
	end
	StepToInput(inputName, function(ok, err)
		if (ok) then
			NotifyInputChanged(inputName)
		end
	end)
end

-- Volume up/down/ramp go through RenderingControl SetVolume (confirmed live,
-- reliable), not IRCC volume buttons: the IRCC volume codes return HTTP 200
-- but confirmed live to have zero effect on this receiver.
local VOLUME_STEP = 2

local function StepVolume(delta)
	GetVolume(function(vol)
		if (vol == nil) then
			return
		end
		local newVol = math.max(0, math.min(100, vol + delta))
		SetVolume(newVol, function(ok)
			if (ok) then
				LAST_KNOWN_VOLUME = newVol
				NotifyVolumeChanged(newVol)
			end
		end)
	end)
end

local function StopVolumeRamp()
	if (VOL_RAMP_TIMER) then
		VOL_RAMP_TIMER:Cancel()
		VOL_RAMP_TIMER = nil
	end
end

local function StartVolumeRamp(delta)
	StopVolumeRamp()
	VOL_RAMP_TIMER = C4:SetTimer(400, function(timer, skips)
		StepVolume(delta)
	end, true)
end

-- Tuner proxy: ON/OFF switch the receiver's physical input to/from TUNER
-- (via the same STR_FunctionPlus/Minus stepping used for the receiver's own
-- SET_INPUT). TUNE_UP/DOWN and PRESET_UP/DOWN have no confirmed-working IRCC
-- code yet (the old .c4i reference used raw IR pulse patterns for these,
-- not IP/IRCC codes -- unlike volume, these haven't been tested live at all,
-- so rather than repeat the volume-code mistake, they're left unimplemented
-- and logged instead of guessing).
local function HandleTunerCommand(strCommand, tParams)
	if (strCommand == 'ON') then
		StepToInput('TUNER', function(ok) if (ok) then C4:SendToProxy(BINDING_TUNER, 'ON', {}, 'NOTIFY') end end)
	elseif (strCommand == 'OFF') then
		C4:SendToProxy(BINDING_TUNER, 'OFF', {}, 'NOTIFY')
	elseif (strCommand == 'TUNE_UP' or strCommand == 'TUNE_DOWN' or strCommand == 'PRESET_UP' or strCommand == 'PRESET_DOWN') then
		DebugLog('Tuner: ' .. strCommand .. ' has no confirmed IRCC code yet, not sent (see PROTOCOL.md)')
	else
		DebugLog('ReceivedFromProxy(tuner): unhandled command ' .. tostring(strCommand))
	end
end

-- AirPlay/Bluetooth: GenericMediaPlayer proxies. ON switches the receiver's
-- input to that Sony source; transport commands reuse the same IRCC
-- play/pause/stop codes as everything else (unverified live for these two
-- specific source modes, but they're the receiver's generic transport codes,
-- not source-specific ones).
local function HandleMediaPlayerCommand(idBinding, sonyInputName, strCommand)
	if (strCommand == 'ON') then
		StepToInput(sonyInputName, function(ok) if (ok) then C4:SendToProxy(idBinding, 'ONLINE_STATUS_CHANGED', { ['online status'] = 'true' }, 'NOTIFY') end end)
	elseif (strCommand == 'PLAY') then
		SendIRCCByName('PLAY')
	elseif (strCommand == 'PAUSE') then
		SendIRCCByName('PAUSE')
	elseif (strCommand == 'STOP') then
		SendIRCCByName('STOP')
	elseif (strCommand == 'PLAYPAUSE') then
		SendIRCCByName('PLAY')
	else
		DebugLog('ReceivedFromProxy(mediaplayer): unhandled command ' .. tostring(strCommand))
	end
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
	DebugLog('ReceivedFromProxy: binding=' .. tostring(idBinding) .. ' cmd=' .. tostring(strCommand))
	DumpParams(tParams)

	if (idBinding == BINDING_TUNER) then
		HandleTunerCommand(strCommand, tParams)
		return
	elseif (idBinding == BINDING_AIRPLAY) then
		HandleMediaPlayerCommand(BINDING_AIRPLAY, 'AirPlay', strCommand)
		return
	elseif (idBinding == BINDING_BLUETOOTH) then
		HandleMediaPlayerCommand(BINDING_BLUETOOTH, 'BLUETOOTH', strCommand)
		return
	elseif (idBinding ~= BINDING_RECEIVER) then
		return
	end

	if (strCommand == 'ON') then
		SetPower(true, function(ok) if (ok) then NotifyPowerChanged(true) end end)
	elseif (strCommand == 'OFF') then
		SetPower(false, function(ok) if (ok) then NotifyPowerChanged(false) end end)
	elseif (strCommand == 'MUTE_ON') then
		SetMute(true, function(ok) if (ok) then LAST_KNOWN_MUTE = true; NotifyMuteChanged(true) end end)
	elseif (strCommand == 'MUTE_OFF') then
		SetMute(false, function(ok) if (ok) then LAST_KNOWN_MUTE = false; NotifyMuteChanged(false) end end)
	elseif (strCommand == 'MUTE_TOGGLE') then
		GetMute(function(muteOn)
			local newState = not (muteOn == true)
			SetMute(newState, function(ok) if (ok) then LAST_KNOWN_MUTE = newState; NotifyMuteChanged(newState) end end)
		end)
	elseif (strCommand == 'SET_VOLUME_LEVEL') then
		local level = FindNumericParam(NormalizeParams(tParams), { 'LEVEL', 'VOLUME', 'VOLUME_LEVEL' }, { 'LEVEL', 'VOL' })
		if (level) then
			SetVolume(level, function(ok) if (ok) then LAST_KNOWN_VOLUME = level; NotifyVolumeChanged(level) end end)
		else
			DebugLog('SET_VOLUME_LEVEL: could not resolve level from params:')
			DumpParams(tParams)
		end
	elseif (strCommand == 'PULSE_VOL_UP') then
		StepVolume(VOLUME_STEP)
	elseif (strCommand == 'PULSE_VOL_DOWN') then
		StepVolume(-VOLUME_STEP)
	elseif (strCommand == 'START_VOL_UP') then
		StartVolumeRamp(VOLUME_STEP)
	elseif (strCommand == 'START_VOL_DOWN') then
		StartVolumeRamp(-VOLUME_STEP)
	elseif (strCommand == 'STOP_VOL_UP' or strCommand == 'STOP_VOL_DOWN') then
		StopVolumeRamp()
	elseif (strCommand == 'SET_INPUT' or strCommand == 'SET_OUTPUT_INPUT' or strCommand == 'CONNECT_OUTPUT') then
		HandleSetInput(tParams)
	elseif (strCommand == 'PURE_DIRECT' or strCommand == 'DISCRETE_ON_SURROUND') then
		SendIRCCByName('PURE_DIRECT')
	else
		DebugLog('ReceivedFromProxy: unhandled command ' .. tostring(strCommand))
	end
end
