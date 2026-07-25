-- Sony CERS ("Media Remote"/"TV SideView" protocol) -- only used to read back
-- the currently-selected input name, which the receiver doesn't expose over
-- UPnP/IRCC. Requires a one-time registration handshake; see PROTOCOL.md #4.
--
-- IMPORTANT (confirmed against a real sniffed Media Remote session, and
-- against this receiver's own manual): registration is NOT a normal
-- request/response call. The receiver's menu path is Settings -> Home
-- Network -> TV SideView Device Registration -> Start Registration, which
-- opens a 30-second window during which it'll accept an incoming register()
-- call; on receiving one, it shows a confirmation prompt ON ITS OWN SCREEN
-- and a human has to accept it there. The HTTP call itself normally gets NO
-- response at all, ever -- that is success, not failure. The only reliable
-- way to know registration actually completed is to try an authenticated
-- call afterward (CersGetCurrentInput below) and see if it now returns 200
-- instead of 403.

-- NOTE: there used to be a RefreshInputOrder() here that overwrote INPUT_ORDER
-- from getSystemInformation's <supportSource> list at startup. That was a
-- mistake and was removed: <supportSource> is a capability advertisement, not
-- the STR_Function step order. They genuinely differ (the advertised list has
-- one "TUNER" and puts BLUETOOTH last; the real cycle has separate FM/AM stops
-- and BLUETOOTH mid-cycle -- measured live, see PROTOCOL.md "Input control").
-- Letting it run clobbered the correct hardcoded INPUT_ORDER with a wrong one.
-- INPUT_ORDER in 01_globals.lua is now the authority and must not be
-- auto-overwritten from supportSource.

local function CersHeaders()
	return {
		['X-CERS-DEVICE-ID'] = CERS_DEVICE_ID,
		['X-CERS-DEVICE-INFO'] = 'Control4Driver',
		['Connection'] = 'close',
	}
end

-- Real CERS getStatus schema, confirmed from a sniffed Media Remote session
-- against a Sony Bravia TV (same protocol family, see PROTOCOL.md):
--   <statusList><status name="viewing">
--     <statusItem field="source" value="Net" />
--     ...
--   </status></statusList>
-- so the receiver's version is expected to carry a
-- <statusItem field="source" value="BD" /> (or whichever current input)
-- somewhere in the same shape. Falls back to the balert reference driver's
-- positional hack (r.text.split("=")[3].split('"')[1]) if that shape isn't
-- what comes back -- not yet confirmed against a real response from THIS
-- receiver specifically, since registration hasn't been completed yet.
local function ParseCersCurrentInput(body)
	if (body == nil or body == '') then
		return nil
	end

	local viaStatusItem = string.match(body, '<statusItem%s+field%s*=%s*"source"%s+value%s*=%s*"([^"]+)"')
	if (viaStatusItem) then
		return viaStatusItem
	end

	-- Preferred: a source="NAME" / input="NAME" style attribute, if present.
	local viaAttr = string.match(body, 'source%s*=%s*"([^"]+)"') or string.match(body, 'input%s*=%s*"([^"]+)"')
	if (viaAttr) then
		return viaAttr
	end

	-- Fallback: replicate the reference driver's positional parse.
	local parts = {}
	for part in string.gmatch(body, '([^=]+)') do
		table.insert(parts, part)
	end
	if (parts[4]) then
		local viaPositional = string.match(parts[4], '"([^"]+)"')
		if (viaPositional) then
			return viaPositional
		end
	end

	return nil
end

-- Deliberately does not gate on the local CERS_REGISTERED flag: that flag
-- only reflects whether OUR register() call got a response, but the
-- receiver's arm-for-pairing window can close mid-handshake and leave the
-- device actually registered server-side even though our client gave up
-- waiting. The real source of truth is whatever the receiver answers right
-- now, so this always asks and updates CERS_REGISTERED/Registration Status
-- from the live result -- self-healing instead of trusting stale local state.
local function CersGetCurrentInput(cb)
	-- 4th arg is the response header table on success, the error string on
	-- failure (see HttpRequest in 03_http.lua).
	HttpGet(CERS_PORT, '/cers/getStatus', CersHeaders(), function(sent, code, body, headersOrErr)
		local err = headersOrErr
		-- Only a real 403 proves we are unregistered. A timeout or any other
		-- status means we simply do not know, and saying "Not Registered"
		-- there is a lie that sticks: it was why the property still read
		-- unregistered after a driver re-add against a receiver that had the
		-- pairing perfectly intact, and why the only apparent cure was
		-- clearing the device on the receiver and starting over.
		if (not sent) then
			UpdateDriverProperty('Registration Status', 'Unknown (no response from receiver)')
			if (cb) then cb(nil, err) end
			return
		end
		if (code == 403) then
			CERS_REGISTERED = false
			UpdateDriverProperty('Registration Status', 'Not Registered')
			if (cb) then cb(nil, 'HTTP 403') end
			return
		end
		if (code ~= 200) then
			UpdateDriverProperty('Registration Status', 'Unknown (HTTP ' .. tostring(code) .. ')')
			if (cb) then cb(nil, 'HTTP ' .. tostring(code)) end
			return
		end
		if (not CERS_REGISTERED) then
			-- Edge-triggered, unconditional: registration just started working.
			-- Length is logged separately because this receiver has been seen
			-- answering 200 with a completely empty body, which is invisible
			-- in a plain concatenated log line.
			local h = (type(headersOrErr) == 'table') and headersOrErr or {}
			local enc = h['content-encoding'] or h['Content-Encoding'] or '(none)'
			local len = h['content-length'] or h['Content-Length'] or '(absent)'
			Log('CersGetCurrentInput: getStatus returned 200 (registered). Body length=' ..
				tostring(body and #body or 0) .. ' Content-Length=' .. tostring(len) ..
				' Content-Encoding=' .. tostring(enc) .. ' body=[' .. tostring(body) .. ']')
		end
		CERS_REGISTERED = true
		UpdateDriverProperty('Registration Status', 'Registered')
		local input = ParseCersCurrentInput(body)
		if (input == nil) then
			if (body == nil or body == '') then
				DebugLog('CersGetCurrentInput: registered, but getStatus returned an empty body; no current-input data to parse')
			else
				DebugLog('CersGetCurrentInput: registered, but could not parse current input from body: ' .. tostring(body))
			end
		end
		if (cb) then cb(input, nil) end
	end)
end

-- Fires 3 attempts ~4s apart instead of just one: the receiver's pairing
-- window is human-timed (30s, opened by walking to the receiver and
-- selecting "Start Registration"), so a single request is easy to miss by a
-- second or two. All output here is unconditional (Log, not DebugLog) so the
-- outcome is visible in Composer's Lua log without needing Debug Mode on.
local function CersRegisterAttempt(attemptNum, maxAttempts)
	local path = '/cers/register?name=' .. UrlEncode(CERS_DEVICE_NAME)
		.. '&registrationType=initial&deviceId=' .. UrlEncode(CERS_DEVICE_ID)

	Log('CersRegister: attempt ' .. attemptNum .. '/' .. maxAttempts .. ' -- GET ' .. path)
	HttpGet(CERS_PORT, path, CersHeaders(), function(sent, code, body, err)
		if (sent and code == 200) then
			Log('CersRegister: attempt ' .. attemptNum .. ' got an explicit HTTP 200 (unusual but fine)')
		else
			-- A response never arriving is the NORMAL case (see file header) --
			-- this is not evidence of failure.
			Log('CersRegister: attempt ' .. attemptNum .. ' no response (' .. tostring(err or code) .. ') -- normal, waiting on the receiver\'s own confirmation prompt')
		end

		if (attemptNum < maxAttempts) then
			C4:SetTimer(4000, function()
				CersRegisterAttempt(attemptNum + 1, maxAttempts)
			end)
		else
			Log('CersRegister: done sending. Checking whether it actually took...')
			CersGetCurrentInput(function(inputName, getErr)
				CERS_REGISTER_IN_PROGRESS = false
				-- Check CERS_REGISTERED (set from the actual HTTP status in
				-- CersGetCurrentInput), not just whether inputName parsed --
				-- registration can succeed (200) even when the current-input
				-- parser can't make sense of this receiver's response body.
				if (CERS_REGISTERED) then
					if (inputName ~= nil) then
						Log('CersRegister: SUCCESS -- registered, current input = ' .. tostring(inputName))
					else
						Log('CersRegister: SUCCESS -- registered, but current input could not be parsed from the response (see the raw body logged above/on next poll -- ParseCersCurrentInput needs updating for this receiver\'s actual schema)')
					end
				else
					Log('CersRegister: still not registered (' .. tostring(getErr) .. '). Was "Start Registration" armed on the receiver during these attempts, and did a confirmation prompt appear on its screen?')
				end
			end)
		end
	end, 5)
end

-- Dumps the receiver's own authoritative IRCC command list. Needs
-- registration (403 otherwise), so only the registered controller can read
-- it. Worth having as an explicit action: the legacy IR driver for this exact
-- model (receiver_Sony_DN840.c4i) carries DISCRETE per-input IR codes (BD,
-- DVD, CD, TUNER, GAME, SAT/CATV, VIDEO, TV), which means the hardware does
-- accept discrete input selection. If matching discrete IRCC codes show up
-- here, StepToInput's FunctionPlus/Minus stepping can be replaced outright
-- and all the current-input state tracking goes away with it.
local function CersDumpCommandList()
	HttpGet(CERS_PORT, '/cers/getRemoteCommandList', CersHeaders(), function(sent, code, body, err)
		if (not sent) then
			Log('CersDumpCommandList: request failed (' .. tostring(err) .. ')')
			return
		end
		if (code ~= 200) then
			Log('CersDumpCommandList: HTTP ' .. tostring(code) ..
				' (403 means this controller is not registered; run "Register with Receiver" first)')
			return
		end
		Log('CersDumpCommandList: raw response follows')
		-- Chunked: Director truncates very long single log lines, and this
		-- response lists every remote command the receiver accepts.
		local n = 1
		while (n <= #body) do
			Log('  ' .. string.sub(body, n, n + 400 - 1))
			n = n + 400
		end
	end)
end

-- The receiver keys a pairing to the device ID it was registered under, so
-- this value IS the registration. If it ever changes, the receiver correctly
-- treats the driver as a brand-new device and the old pairing is dead, which
-- is exactly what happened after deleting and re-adding the driver: the
-- property reset to blank and got regenerated. It regenerates to the same
-- string on the same controller (C4:GetUniqueMAC is the Director box's own
-- MAC, which is stable), but NOT if the driver comes back on a different
-- controller -- two different IDs were observed that way.
--
-- So: generate once, at startup, into a user-editable property. If a pairing
-- ever needs to be carried across a re-add (or a controller swap), the ID can
-- simply be pasted back in and the existing registration keeps working, with
-- no need to clear the device on the receiver and pair again.
--
-- Prefix matters too: the receiver's own menu for this feature is named "TV
-- SideView Device Registration", and the reference implementation that works
-- against this exact model registers as "TVSideView:<mac>". An arbitrary
-- prefix is silently ignored (see PROTOCOL.md).
local function EnsureCersDeviceId()
	if (CERS_DEVICE_ID ~= nil and CERS_DEVICE_ID ~= '') then
		return CERS_DEVICE_ID
	end
	local mac = C4.GetUniqueMAC and SafeCall(function() return C4:GetUniqueMAC() end)
	CERS_DEVICE_ID = 'TVSideView:' .. tostring(mac or 'c0-01-fa-ce-d0-0d')
	UpdateDriverProperty('CERS Device ID', CERS_DEVICE_ID)
	Log('EnsureCersDeviceId: generated ' .. CERS_DEVICE_ID ..
		'. Keep a copy: pasting this back into the CERS Device ID property preserves an existing pairing across a driver re-add.')
	return CERS_DEVICE_ID
end

local function CersRegister()
	if (CERS_REGISTER_IN_PROGRESS) then
		Log('CersRegister: already in progress, ignoring extra click -- wait for the current attempt sequence to finish')
		return
	end
	CERS_REGISTER_IN_PROGRESS = true
	EnsureCersDeviceId()
	UpdateDriverProperty('Registration Status', 'Requesting... (arm "Start Registration" on the receiver now if you haven\'t)')
	CersRegisterAttempt(1, 3)
end
