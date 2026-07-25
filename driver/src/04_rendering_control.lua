-- RenderingControl (standard UPnP AV) -- volume and mute. Confirmed working
-- against the real receiver with zero authentication; see PROTOCOL.md #1.

local function GetVolume(cb)
	SoapCall(HTTP_PORT, RENDERING_CONTROL_PATH, RENDERING_CONTROL_SERVICE, 'GetVolume',
		'<InstanceID>0</InstanceID><Channel>Master</Channel>',
		function(ok, body, err)
			if (not ok) then
				if (cb) then cb(nil, err) end
				return
			end
			local vol = tonumber(ExtractXmlTag(body, 'CurrentVolume'))
			if (cb) then cb(vol, nil) end
		end)
end

local function SetVolume(level, cb)
	level = math.max(0, math.min(100, tonumber(level) or 0))
	SoapCall(HTTP_PORT, RENDERING_CONTROL_PATH, RENDERING_CONTROL_SERVICE, 'SetVolume',
		'<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredVolume>' .. level .. '</DesiredVolume>',
		function(ok, body, err)
			if (cb) then cb(ok, err) end
		end)
end

local function GetMute(cb)
	SoapCall(HTTP_PORT, RENDERING_CONTROL_PATH, RENDERING_CONTROL_SERVICE, 'GetMute',
		'<InstanceID>0</InstanceID><Channel>Master</Channel>',
		function(ok, body, err)
			if (not ok) then
				if (cb) then cb(nil, err) end
				return
			end
			local mute = ExtractXmlTag(body, 'CurrentMute')
			if (cb) then cb(mute == '1' or mute == 'true', nil) end
		end)
end

local function SetMute(muteOn, cb)
	SoapCall(HTTP_PORT, RENDERING_CONTROL_PATH, RENDERING_CONTROL_SERVICE, 'SetMute',
		'<InstanceID>0</InstanceID><Channel>Master</Channel><DesiredMute>' .. (muteOn and '1' or '0') .. '</DesiredMute>',
		function(ok, body, err)
			if (cb) then cb(ok, err) end
		end)
end
