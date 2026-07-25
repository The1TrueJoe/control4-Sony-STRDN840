-- AVTransport -- the receiver's own media renderer, on the same 8080 UPnP
-- endpoint as RenderingControl/IRCC. This is where the CURRENT INPUT actually
-- comes from on this receiver, and it needs NO authentication and NO CERS
-- registration (confirmed live; see PROTOCOL.md "Input control").
--
-- One GetPositionInfo call yields both signals:
--   * <TrackURI> -- a stable per-source URI (file://FM, file://USB, file://BT,
--     file://MusicServices, empty for idle HOME NETWORK, or file://AudioIn for
--     any of the physical HDMI/analog inputs).
--   * <TrackMetaData> -- XML-escaped; its <dc:title> names the specific
--     physical input (TV, BD, DVD, GAME, SAT/CATV, VIDEO, SA-CD/CD) when the
--     URI is the shared file://AudioIn.

local function MapAvtToInputName(trackUri, title)
	trackUri = trackUri or ''
	if (trackUri == AVT_AUDIOIN_URI) then
		-- Physical input; the title is already our canonical name.
		return (title ~= nil and title ~= '') and title or nil
	end
	return AVT_URI_TO_INPUT[trackUri]
end

-- cb(inputName, err). inputName is a name in INPUT_ORDER on success, nil on
-- failure or on an input AVTransport doesn't name (e.g. HOME NETWORK actively
-- streaming, where dc:title is the track, not the input -- handled by URI).
local function GetCurrentInput(cb)
	SoapCall(HTTP_PORT, AVTRANSPORT_PATH, AVTRANSPORT_SERVICE, 'GetPositionInfo',
		'<InstanceID>0</InstanceID>',
		function(ok, body, err)
			if (not ok) then
				if (cb) then cb(nil, err) end
				return
			end
			local trackUri = ExtractXmlTag(body, 'TrackURI') or ''
			local metaRaw = ExtractXmlTag(body, 'TrackMetaData')
			local title = nil
			if (metaRaw ~= nil and metaRaw ~= '') then
				title = ExtractXmlTag(XmlUnescape(metaRaw), 'dc:title')
			end
			local input = MapAvtToInputName(trackUri, title)
			if (input == nil) then
				DebugLog('GetCurrentInput: unmapped AVTransport state TrackURI="' ..
					tostring(trackUri) .. '" title="' .. tostring(title) .. '"')
			end
			if (cb) then cb(input, nil) end
		end)
end
