-- UPnP GENA eventing for RenderingControl (volume/mute). Replaces polling for
-- these two values entirely when subscribed: the receiver pushes a NOTIFY to
-- a small local callback server the instant volume or mute changes (from
-- this driver, the physical remote, or any other controller), instead of us
-- asking every N seconds. Standard UPnP eventing (RFC-ish GENA over HTTP),
-- not Sony-specific -- see PROTOCOL.md.
--
-- Subscriptions expire (TIMEOUT header) and are renewed via a single timer
-- well before that, not polled. If the callback server or subscription is
-- down for any reason, 09_polling.lua falls back to actively polling volume/
-- mute so state never goes permanently stale.

local function ParseLastChangeNotify(body)
	local lastChangeRaw = ExtractXmlTag(body, 'LastChange')
	if (not lastChangeRaw) then
		return nil, nil
	end
	local decoded = XmlUnescape(lastChangeRaw)
	local volume = tonumber(string.match(decoded, '<Volume%s+channel="Master"%s+val="(%d+)"'))
	local muteStr = string.match(decoded, '<Mute%s+channel="Master"%s+val="(%d+)"')
	local mute = (muteStr ~= nil) and (muteStr == '1') or nil
	return volume, mute
end

local function GenaCallbackUrl()
	local controllerIp = SafeCall(function() return C4:GetControllerNetworkAddress() end)
	if (not controllerIp or not GENA_SERVER_PORT) then
		return nil
	end
	return '<http://' .. controllerIp .. ':' .. GENA_SERVER_PORT .. '/notify>'
end

local function ScheduleGenaRenew(afterSec)
	if (GENA_RENEW_TIMER) then
		GENA_RENEW_TIMER:Cancel()
		GENA_RENEW_TIMER = nil
	end
	local delayMs = math.max(30, afterSec) * 1000
	GENA_RENEW_TIMER = C4:SetTimer(delayMs, function()
		GenaRenew()
	end)
end

-- Shared success tail for both SUBSCRIBE (initial) and SUBSCRIBE (renewal):
-- extract the granted TIMEOUT and schedule the next renewal. Only the
-- initial subscribe captures a (new) SID -- renewal reuses the existing one.
local function HandleGenaSubscribeSuccess(headersOrErr, captureSid)
	local respHeaders = headersOrErr or {}
	if (captureSid) then
		GENA_SID = respHeaders['sid'] or respHeaders['SID']
		DebugLog('GenaSubscribe: SID=' .. tostring(GENA_SID))
	end
	local timeoutHeader = respHeaders['timeout'] or respHeaders['TIMEOUT'] or ('Second-' .. GENA_REQUESTED_TIMEOUT_SEC)
	local grantedSec = tonumber(string.match(timeoutHeader, '(%d+)')) or GENA_REQUESTED_TIMEOUT_SEC
	ScheduleGenaRenew(math.max(60, grantedSec - GENA_RENEW_MARGIN_SEC))
end

function GenaSubscribe()
	if (not UsesNetwork()) then
		return
	end
	if (not GENA_SERVER_ACTIVE or not GENA_SERVER_PORT) then
		DebugLog('GenaSubscribe: callback server not ready yet')
		return
	end
	local callback = GenaCallbackUrl()
	if (not callback) then
		DebugLog('GenaSubscribe: could not determine controller address')
		return
	end
	local headers = {
		['CALLBACK'] = callback,
		['NT'] = 'upnp:event',
		['TIMEOUT'] = 'Second-' .. GENA_REQUESTED_TIMEOUT_SEC,
	}
	HttpCustom('SUBSCRIBE', HTTP_PORT, RENDERING_CONTROL_EVENT_PATH, headers, function(sent, code, body, headersOrErr)
		if (not sent or code ~= 200) then
			DebugLog('GenaSubscribe failed: ' .. tostring(headersOrErr))
			GENA_SID = nil
			-- Retry in a couple of minutes rather than hammering the receiver.
			ScheduleGenaRenew(120)
			return
		end
		HandleGenaSubscribeSuccess(headersOrErr, true)
	end)
end

function GenaRenew()
	if (not GENA_SID) then
		GenaSubscribe()
		return
	end
	local headers = {
		['SID'] = GENA_SID,
		['TIMEOUT'] = 'Second-' .. GENA_REQUESTED_TIMEOUT_SEC,
	}
	HttpCustom('SUBSCRIBE', HTTP_PORT, RENDERING_CONTROL_EVENT_PATH, headers, function(sent, code, body, headersOrErr)
		if (not sent or code ~= 200) then
			DebugLog('GenaRenew failed, re-subscribing from scratch: ' .. tostring(headersOrErr))
			GENA_SID = nil
			GenaSubscribe()
			return
		end
		HandleGenaSubscribeSuccess(headersOrErr, false)
	end)
end

-- bSkipNetwork: drop the subscription locally without telling the receiver.
-- Used on driver teardown, where starting any new HTTP request is unsafe
-- (see the guard at the top of HttpRequest in 03_http.lua). Skipping the
-- polite UNSUBSCRIBE costs nothing real: the receiver only ever grants a
-- 300s lease, so an abandoned subscription expires on its own, and it stops
-- pushing NOTIFYs to a dead callback port well before that anyway.
function GenaUnsubscribe(bSkipNetwork)
	if (GENA_RENEW_TIMER) then
		GENA_RENEW_TIMER:Cancel()
		GENA_RENEW_TIMER = nil
	end
	if (not GENA_SID) then
		return
	end
	if (not bSkipNetwork) then
		HttpCustom('UNSUBSCRIBE', HTTP_PORT, RENDERING_CONTROL_EVENT_PATH, { ['SID'] = GENA_SID }, function() end)
	end
	GENA_SID = nil
end

local function HandleGenaNotifyBody(body)
	local volume, mute = ParseLastChangeNotify(body)
	if (volume ~= nil and volume ~= LAST_KNOWN_VOLUME) then
		LAST_KNOWN_VOLUME = volume
		NotifyVolumeChanged(volume)
	end
	if (mute ~= nil and mute ~= LAST_KNOWN_MUTE) then
		LAST_KNOWN_MUTE = mute
		NotifyMuteChanged(mute)
	end
end

-- Minimal raw-HTTP-request parser for incoming NOTIFY callbacks: buffers
-- until the header/body boundary and full Content-Length are in, replies 200
-- OK, and discards the buffer. GENA NOTIFY bodies are a few hundred bytes, so
-- no chunked-transfer handling is needed here.
local function TryParseBufferedRequest(handle)
	local buf = GENA_NOTIFY_BUFFERS[handle]
	if (not buf) then
		return
	end
	local headerEnd = string.find(buf, '\r\n\r\n', 1, true)
	if (not headerEnd) then
		return
	end
	local headerText = string.sub(buf, 1, headerEnd - 1)
	-- The receiver sends "CONTENT-LENGTH" in capitals; header names are case-insensitive.
	local contentLength = tonumber(string.match(string.lower(headerText), 'content%-length:%s*(%d+)')) or 0
	local bodyStart = headerEnd + 4
	local bodyReceived = #buf - bodyStart + 1
	if (bodyReceived < contentLength) then
		return -- wait for more data
	end
	local body = string.sub(buf, bodyStart, bodyStart + contentLength - 1)
	GENA_NOTIFY_BUFFERS[handle] = nil

	SafeCall(function()
		C4:ServerSend(handle, 'HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
		C4:ServerCloseClient(handle)
	end)

	HandleGenaNotifyBody(body)
end

function OnServerStatusChanged(nPort, strStatus)
	DebugLog('GENA callback server ' .. tostring(strStatus) .. ' on port ' .. tostring(nPort))
	if (strStatus == 'ONLINE') then
		GENA_SERVER_PORT = nPort
		GENA_SERVER_ACTIVE = true
		GenaSubscribe()
	else
		GENA_SERVER_ACTIVE = false
	end
end

function OnServerConnectionStatusChanged(nHandle, nPort, strStatus, strIP)
	if (strStatus == 'ONLINE') then
		GENA_NOTIFY_BUFFERS[nHandle] = ''
	else
		GENA_NOTIFY_BUFFERS[nHandle] = nil
	end
end

function OnServerDataIn(nHandle, strData, strclientAddress, strPort)
	GENA_NOTIFY_BUFFERS[nHandle] = (GENA_NOTIFY_BUFFERS[nHandle] or '') .. strData
	TryParseBufferedRequest(nHandle)
end

local function StartGenaServer()
	if (GENA_SERVER_REQUESTED) then
		return
	end
	GENA_SERVER_REQUESTED = true
	local ok, err = C4:CreateServer(GENA_CALLBACK_PORT, '', false)
	if (not ok) then
		GENA_SERVER_REQUESTED = false
		DebugLog('StartGenaServer: failed: ' .. tostring(err))
	end
end

local function StopGenaServer(bSkipNetwork)
	GenaUnsubscribe(bSkipNetwork)
	-- C4:CreateServer's listening socket is not released automatically --
	-- the DriverWorks server-sockets doc pairs it with an explicit
	-- C4:DestroyServer(port). Not calling this left a socket open past
	-- driver deletion, which is the likely cause of Director crashing when
	-- this driver was removed from a project.
	if (GENA_SERVER_PORT) then
		SafeCall(function() C4:DestroyServer(GENA_SERVER_PORT) end)
	end
	GENA_SERVER_ACTIVE = false
	GENA_SERVER_REQUESTED = false
	GENA_SERVER_PORT = nil
end
