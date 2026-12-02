-- Outbound proxy notifications (Composer Pro / Navigator device state).
-- Split into its own file, ordered before both polling (08) and the proxy
-- command dispatcher (09), since both call these. These fire on every state
-- change during normal operation, so they're DebugLog (Debug Mode gated),
-- not Log -- unlike registration/startup, this isn't a rare deliberate event,
-- it'd spam the log constantly if left unconditional.

local function NotifyPowerChanged(isOn)
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' ' .. (isOn and 'ON' or 'OFF'))
	C4:SendToProxy(BINDING_RECEIVER, isOn and 'ON' or 'OFF', {}, 'NOTIFY')
end

-- The receiver proxy keys these by output (seen live: Director's own SET_INPUT
-- carries INPUT and OUTPUT, for 2000 and 7000), so volume, mute and input are
-- reported on every output they apply to, with the proxy's own key names.
local VOLUME_OUTPUTS = { OUTPUT_AUDIO_BINDING_ID, OUTPUT_ROOM_BINDING_ID }

local function NotifyVolumeChanged(level)
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' VOLUME_LEVEL_CHANGED LEVEL=' .. tostring(level))
	for _, out in ipairs(VOLUME_OUTPUTS) do
		C4:SendToProxy(BINDING_RECEIVER, 'VOLUME_LEVEL_CHANGED', { LEVEL = level, OUTPUT = out }, 'NOTIFY')
	end
end

local function NotifyMuteChanged(muteOn)
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' MUTE_CHANGED MUTE=' .. tostring(muteOn))
	for _, out in ipairs(VOLUME_OUTPUTS) do
		C4:SendToProxy(BINDING_RECEIVER, 'MUTE_CHANGED', { MUTE = muteOn, OUTPUT = out }, 'NOTIFY')
	end
end

-- The outputs an input feeds: video inputs (1xxx) the video out, audio inputs
-- (3xxx) the audio out, and both the room end-point.
local function OutputsFor(bindingId)
	return { (bindingId < 3000) and OUTPUT_VIDEO_BINDING_ID or OUTPUT_AUDIO_BINDING_ID, OUTPUT_ROOM_BINDING_ID }
end

local function NotifyInputBinding(bindingId, outputs)
	for _, out in ipairs(outputs or OutputsFor(bindingId)) do
		DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' INPUT_OUTPUT_CHANGED INPUT=' .. bindingId .. ' OUTPUT=' .. out)
		C4:SendToProxy(BINDING_RECEIVER, 'INPUT_OUTPUT_CHANGED', { INPUT = bindingId, OUTPUT = out }, 'NOTIFY')
	end
end

local function NotifyInputChanged(inputName)
	local bindingId = INPUT_NAME_TO_BINDING[inputName]
	if (not bindingId) then
		DebugLog('NotifyInputChanged: "' .. tostring(inputName) .. '" has no known binding id, not sent')
		return
	end
	NotifyInputBinding(bindingId)
end
