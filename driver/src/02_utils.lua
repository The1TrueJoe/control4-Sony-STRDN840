-- Generic helpers shared by every other module.

local function Trim(value)
	value = tostring(value or '')
	return (string.gsub(value, '^%s*(.-)%s*$', '%1'))
end

local function SafeCall(fn)
	local ok, result = pcall(fn)
	if (ok) then
		return result
	end
	return nil
end

-- Always prints, regardless of the "Debug Mode" property -- Composer's Lua
-- log shows print() output unconditionally either way, so gating everything
-- behind Debug Mode just hides useful status (registration outcome, notify
-- traffic) by default. Reserve DebugLog for genuinely verbose stuff (raw
-- param dumps, every HTTP call).
local function Log(message)
	print(LOG_PREFIX .. tostring(message))
end

local function DebugLog(message)
	if (DEBUGPRINT) then
		print(LOG_PREFIX .. tostring(message))
	end
end

local function UrlEncode(value)
	value = tostring(value or '')
	value = string.gsub(value, '([^%w%-%.%_%~])', function(c)
		return string.format('%%%02X', string.byte(c))
	end)
	return value
end

local XML_ENTITIES = { ['&lt;'] = '<', ['&gt;'] = '>', ['&quot;'] = '"', ['&apos;'] = "'", ['&amp;'] = '&' }
local function XmlUnescape(value)
	value = tostring(value or '')
	return (string.gsub(value, '(&%a+;)', XML_ENTITIES))
end

local function UpdateDriverProperty(name, value)
	if (C4 and C4.UpdateProperty) then
		SafeCall(function()
			C4:UpdateProperty(name, tostring(value or ''))
		end)
	end
end

-- Returns a shallow copy of tParams with all keys upper-cased and spaces
-- turned into underscores, so lookups are resilient to the exact key
-- spelling/casing Control4 sends (SDK docs describe params by display name,
-- not literal Lua table key - see PROTOCOL.md "Open questions").
local function NormalizeParams(tParams)
	local out = {}
	if (type(tParams) == 'table') then
		for k, v in pairs(tParams) do
			local key = string.upper(string.gsub(tostring(k), '[%s%-]+', '_'))
			out[key] = v
		end
	end
	return out
end

local function DumpParams(tParams)
	if (not DEBUGPRINT) then
		return
	end
	if (type(tParams) ~= 'table') then
		DebugLog('  (no params)')
		return
	end
	for k, v in pairs(tParams) do
		DebugLog('  param: ' .. tostring(k) .. ' = ' .. tostring(v))
	end
end
