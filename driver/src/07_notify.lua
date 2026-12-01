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

local function NotifyVolumeChanged(level)
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' VOLUME_LEVEL_CHANGED LEVEL=' .. tostring(level))
	C4:SendToProxy(BINDING_RECEIVER, 'VOLUME_LEVEL_CHANGED', { LEVEL = level, OUTPUT = OUTPUT_AUDIO_BINDING_ID }, 'NOTIFY')
end

local function NotifyMuteChanged(muteOn)
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' MUTE_CHANGED MUTE=' .. tostring(muteOn))
	C4:SendToProxy(BINDING_RECEIVER, 'MUTE_CHANGED', { MUTE = muteOn }, 'NOTIFY')
end

local function NotifyInputChanged(inputName)
	local bindingId = INPUT_NAME_TO_BINDING[inputName]
	if (not bindingId) then
		DebugLog('NotifyInputChanged: "' .. tostring(inputName) .. '" has no known binding id, not sent')
		return
	end
	-- Video inputs are 1000-1099, audio inputs 3000-3099 (receiver proxy docs).
	local outputId = (bindingId < 3000) and OUTPUT_VIDEO_BINDING_ID or OUTPUT_AUDIO_BINDING_ID
	DebugLog('SendToProxy ' .. BINDING_RECEIVER .. ' INPUT_OUTPUT_CHANGED InputBindingID=' .. bindingId .. ' OutputBindingID=' .. outputId)
	C4:SendToProxy(BINDING_RECEIVER, 'INPUT_OUTPUT_CHANGED', { InputBindingID = bindingId, OutputBindingID = outputId }, 'NOTIFY')
end
