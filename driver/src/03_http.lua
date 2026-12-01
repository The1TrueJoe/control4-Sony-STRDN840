-- HTTP transport (C4:url() interface, available since DriverWorks 2.10.5) and
-- a thin SOAP envelope helper on top of it. No connection XML / network
-- binding is needed -- C4:url() takes a full URL per call, resolved from the
-- "Receiver IP Address" property (static IP / DHCP reservation).

local function ResolveIpAddress()
	if (IP_ADDRESS ~= nil and IP_ADDRESS ~= '') then
		return IP_ADDRESS
	end
	return nil
end

local function HttpRequest(method, port, path, headers, body, cb, timeoutSec)
	-- Never start a new request once teardown has begun. C4:url() registers
	-- an OnDone closure with Director and invokes it whenever the response
	-- (or timeout) lands, which can easily be seconds later. If the driver is
	-- being deleted, that callback fires into a Lua state Director has already
	-- destroyed. That is a use-after-free at the C++ level, not a catchable
	-- Lua error, and it takes Director down with it -- which is what deleting
	-- this driver was doing: OnDriverDestroyed called StopGenaServer, which
	-- called GenaUnsubscribe, which started an outbound UNSUBSCRIBE right as
	-- the VM was going away.
	if (DRIVER_DESTROYING) then
		return
	end

	local ip = ResolveIpAddress()
	if (ip == nil) then
		DebugLog('HttpRequest: no Receiver IP Address configured')
		if (cb) then
			cb(false, nil, nil, 'no receiver address available')
		end
		return
	end

	local url = 'http://' .. ip .. ':' .. tostring(port) .. path
	local transfer = C4:url()
	ACTIVE_TRANSFERS[transfer] = true

	transfer:OnDone(function(t, responses, errCode, errMsg)
		ACTIVE_TRANSFERS[transfer] = nil
		if (DRIVER_DESTROYING) then
			return
		end
		if (errCode ~= 0) then
			DebugLog('HTTP ' .. method .. ' ' .. url .. ' failed: ' .. tostring(errMsg))
			if (cb) then
				cb(false, nil, nil, errMsg)
			end
			return
		end
		local resp = responses[#responses]
		DebugLog('HTTP ' .. method .. ' ' .. url .. ' -> ' .. tostring(resp.code))
		if (cb) then
			cb(true, resp.code, resp.body, resp.headers)
		end
	end)

	transfer:SetOptions({ ['timeout'] = timeoutSec or 8, ['connect_timeout'] = 4 })

	if (method == 'GET') then
		transfer:Get(url, headers or {})
	elseif (method == 'POST') then
		transfer:Post(url, body or '', headers or {})
	else
		transfer:Custom(url, method, body or '', headers or {})
	end
end

-- Requests already in flight at teardown would otherwise call back into a
-- destroyed Lua state; the guard above only stops new ones.
local function CancelAllTransfers()
	for transfer, _ in pairs(ACTIVE_TRANSFERS) do
		SafeCall(function() transfer:Cancel() end)
	end
	ACTIVE_TRANSFERS = {}
end

local function HttpGet(port, path, headers, cb, timeoutSec)
	HttpRequest('GET', port, path, headers, nil, cb, timeoutSec)
end

local function HttpPost(port, path, body, headers, cb)
	HttpRequest('POST', port, path, headers, body, cb)
end

-- Custom HTTP method (SUBSCRIBE/UNSUBSCRIBE for GENA eventing -- see 07_gena.lua).
local function HttpCustom(method, port, path, headers, cb)
	HttpRequest(method, port, path, headers, nil, cb)
end

-- Extracts the first <tagName>...</tagName> value from an XML/SOAP body.
local function ExtractXmlTag(body, tagName)
	if (body == nil) then
		return nil
	end
	return string.match(body, '<' .. tagName .. '[^>]*>([^<]*)</' .. tagName .. '>')
end

local function BuildSoapEnvelope(serviceType, action, argsXml)
	return '<?xml version="1.0"?>'
		.. '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
		.. '<s:Body><u:' .. action .. ' xmlns:u="' .. serviceType .. '">'
		.. (argsXml or '')
		.. '</u:' .. action .. '></s:Body></s:Envelope>'
end

-- Calls a UPnP/SOAP action. cb(ok, responseBody, errMsg) - ok is true only on
-- HTTP 200; a well-formed SOAP fault still comes back as HTTP 500, which is
-- surfaced as ok=false here.
local function SoapCall(port, path, serviceType, action, argsXml, cb)
	local body = BuildSoapEnvelope(serviceType, action, argsXml)
	local headers = {
		['SOAPAction'] = '"' .. serviceType .. '#' .. action .. '"',
		['Content-Type'] = 'text/xml; charset=utf-8',
	}
	HttpPost(port, path, body, headers, function(sent, code, respBody, errMsg)
		if (not sent) then
			if (cb) then
				cb(false, nil, errMsg)
			end
			return
		end
		if (code ~= 200) then
			if (cb) then
				cb(false, respBody, 'HTTP ' .. tostring(code))
			end
			return
		end
		if (cb) then
			cb(true, respBody, nil)
		end
	end)
end
