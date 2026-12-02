-- Runtime state, constants, and configuration defaults.
-- All shared module-level variables are declared here so every subsequent
-- source file can reference them after concatenation.

-- driver.xml's <version>, which the build stamps with the commit count.
local DRIVER_VERSION = tostring(C4.GetDriverConfigInfo and C4:GetDriverConfigInfo('version') or '?')
local LOG_PREFIX = '[Sony STR-DN840] '

-- Proxy binding IDs. Tuner and the two streaming sources (AirPlay,
-- Bluetooth) are separate child proxies per Control4's own DriverWorks
-- conventions (Tuner has its own AM/FM antenna inputs; streaming sources are
-- GenericMediaPlayer proxies) -- NOT receiver connections/inputs.
local BINDING_RECEIVER = 5001
local BINDING_TUNER = 5002
local BINDING_AIRPLAY = 5003
local BINDING_BLUETOOTH = 5004
local OUTPUT_VIDEO_BINDING_ID = 2000
local OUTPUT_AUDIO_BINDING_ID = 4000
-- The room end-point (Main Zone Room Selection): Director selects inputs and reads volume on it too.
local OUTPUT_ROOM_BINDING_ID = 7000

-- Hidden receiver inputs fed by the Tuner/AirPlay/Bluetooth proxies'
-- idautobind outputs (driver.xml). Selecting one of those sources in a room
-- arrives as SET_INPUT on the receiver proxy with one of these ids.
local BINDING_TUNER_IN = 3009
local BINDING_AIRPLAY_IN = 3010
local BINDING_BLUETOOTH_IN = 3011

-- IR emitter connection (driver.xml), used when Control Method includes IR.
local IR_BINDING = 1

-- Inputs the remote has a discrete IR button for (the network IRCC service
-- rejects these codes; see PROTOCOL.md "Input control").
local IR_INPUT_CODES = {
	['BD'] = 'INPUT_BD',
	['DVD'] = 'INPUT_DVD',
	['GAME'] = 'INPUT_GAME',
	['SAT/CATV'] = 'INPUT_SAT_CATV',
	['VIDEO'] = 'INPUT_VIDEO',
	['TV'] = 'INPUT_TV',
	['SA-CD/CD'] = 'INPUT_SA_CD_CD',
	['TUNER'] = 'INPUT_TUNER',
}

-- Fixed for this hardware -- not exposed as properties, one less thing to
-- configure.
local HTTP_PORT = 8080
local CERS_PORT = 50001

-- Binding IDs per driver.xml <connections>, mirrored from the known-working
-- receiver_Sony_DN840.c4i (legacy IR driver for this exact model): inputs
-- that can carry more than one connector type get both a video and an audio
-- connection; both legs resolve to the same Sony input name below, since
-- Control4 may address either one depending on how the room binds it.
-- 3009-3011 are the hidden inputs the Tuner/AirPlay/Bluetooth proxies feed;
-- Director selects them with SET_INPUT like any other input. 'TUNER' and
-- 'AirPlay' aren't step-ring names: StepToInput resolves them (05_ircc.lua).
local INPUT_BINDING_TO_NAME = {
	[1000] = 'BD',
	[1001] = 'DVD',
	[1002] = 'GAME',
	[1003] = 'SAT/CATV',
	[3003] = 'SAT/CATV',
	[1004] = 'VIDEO',
	[3005] = 'VIDEO',
	[1005] = 'SA-CD/CD',
	[3004] = 'SA-CD/CD',
	[3006] = 'TV',
	[3009] = 'TUNER',
	[3010] = 'AirPlay',
	[3011] = 'BLUETOOTH',
}

-- Preferred (video, if it has one, else audio) binding id per input name --
-- used when the driver needs to report a single canonical id back to Control4
-- (e.g. in INPUT_OUTPUT_CHANGED notifications).
local INPUT_NAME_TO_BINDING = {
	['BD'] = 1000,
	['DVD'] = 1001,
	['GAME'] = 1002,
	['SAT/CATV'] = 1003,
	['VIDEO'] = 1004,
	['SA-CD/CD'] = 1005,
	['TV'] = 3006,
	['FM'] = 3009,
	['AM'] = 3009,
	['BLUETOOTH'] = 3011,
}

-- The ACTUAL STR_FunctionPlus/Minus cycle order, measured live by stepping
-- the real receiver one press at a time and reading the resulting input back
-- from AVTransport after each press (see PROTOCOL.md "Input control"). This is
-- NOT the getSystemInformation <supportSource> order -- that list is a
-- capability advertisement, not the physical cycle order, and using it made
-- stepping land on the wrong input. Key corrections this revealed:
--   * The tuner is TWO separate cycle stops, "FM" then "AM", not one "TUNER".
--   * BLUETOOTH sits mid-cycle (after USB), not at the end.
--   * AirPlay is NOT in the step cycle at all (it activates automatically when
--     an AirPlay stream connects; you can't STR_Function-step onto it).
-- Do not "tidy" this list against getSystemInformation again; the receiver's
-- own step behaviour is the authority, and it is what this matches.
local INPUT_ORDER = {'BD', 'DVD', 'GAME', 'SAT/CATV', 'VIDEO', 'TV', 'SA-CD/CD', 'FM', 'AM', 'USB', 'BLUETOOTH', 'HOME NETWORK', 'SEN'}

-- Current input is read from the receiver's own AVTransport service, NOT CERS
-- (confirmed live, unauthenticated, always available -- no registration, no
-- empty-body problem; see PROTOCOL.md). GetMediaInfo's CurrentURI is the
-- robust signal that identifies every cycle position even when there is no
-- track title; for the shared "file://AudioIn" physical inputs, GetPositionInfo's
-- <dc:title> then names the specific one. This maps CurrentURI -> our canonical
-- input name; an AudioIn URI defers to the title instead.
local AVT_URI_TO_INPUT = {
	['file://FM'] = 'FM',
	['file://AM'] = 'AM',
	['file://USB'] = 'USB',
	['file://BT'] = 'BLUETOOTH',
	['file://MusicServices'] = 'SEN',
	-- An empty URI is idle HOME NETWORK or standby; they read the same, so it
	-- names no input (and counts as off, see GetPowerStatus).
	-- 'file://AudioIn' is intentionally absent: it means "a physical input",
	-- and the specific one comes from <dc:title>.
}
local AVT_AUDIOIN_URI = 'file://AudioIn'

-- Confirmed-working IRCC codes (credit: balert/Sony-STR-DN840-Remote-Python).
-- These are IR-over-IP codes sent via X_SendIRCC; see PROTOCOL.md section 3.
local IRCC_CODES = {
	POWER_TOGGLE = 'AAAAAgAAADAAAAAVAQ==',
	MUTE_TOGGLE = 'AAAAAgAAADAAAAAUAQ==',
	MUTE_ON = 'AAAAAwAADRAAAAAgAQ==',
	MUTE_OFF = 'AAAAAwAADRAAAAAhAQ==',
	CONFIRM = 'AAAAAgAAADAAAAAMAQ==',
	HOME = 'AAAAAgAAADAAAABTAQ==',
	DISPLAY = 'AAAAAgAAADAAAABLAQ==',
	RETURN = 'AAAAAwAAARAAAAB9AQ==',
	OPTIONS = 'AAAAAwAAARAAAABzAQ==',
	FUNCTION_PLUS = 'AAAAAgAAALAAAABpAQ==',
	FUNCTION_MINUS = 'AAAAAgAAALAAAABqAQ==',
	PLAY = 'AAAAAwAAARAAAAAyAQ==',
	PAUSE = 'AAAAAwAAARAAAAA5AQ==',
	STOP = 'AAAAAwAAARAAAAA4AQ==',
	NEXT = 'AAAAAwAAARAAAAAxAQ==',
	PREV = 'AAAAAwAAARAAAAAwAQ==',
	SHUFFLE = 'AAAAAwAAARAAAAAqAQ==',
	REPEAT = 'AAAAAwAAARAAAAAsAQ==',
	FAST_FORWARD = 'AAAAAwAAARAAAAA0AQ==',
	FAST_REWIND = 'AAAAAwAAARAAAAAzAQ==',
	VOLUME_UP = 'AAAAAgAAADAAAAASAQ==',
	VOLUME_DOWN = 'AAAAAgAAADAAAAATAQ==',
	UP = 'AAAAAgAAALAAAAB4AQ==',
	DOWN = 'AAAAAgAAALAAAAB5AQ==',
	LEFT = 'AAAAAgAAALAAAAB6AQ==',
	RIGHT = 'AAAAAgAAALAAAAB7AQ==',
	NUMBER_0 = 'AAAAAgAAADAAAAAJAQ==',
	NUMBER_1 = 'AAAAAgAAADAAAAAAAQ==',
	NUMBER_2 = 'AAAAAgAAADAAAAABAQ==',
	NUMBER_3 = 'AAAAAgAAADAAAAACAQ==',
	NUMBER_4 = 'AAAAAgAAADAAAAADAQ==',
	NUMBER_5 = 'AAAAAgAAADAAAAAEAQ==',
	NUMBER_6 = 'AAAAAgAAADAAAAAFAQ==',
	NUMBER_7 = 'AAAAAgAAADAAAAAGAQ==',
	NUMBER_8 = 'AAAAAgAAADAAAAAHAQ==',
	NUMBER_9 = 'AAAAAgAAADAAAAAIAQ==',
	PURE_DIRECT = 'AAAAAwAABRAAAAB5AQ==',
}

-- UPnP/SOAP endpoints (paths are fixed and non-obvious; see PROTOCOL.md).
local RENDERING_CONTROL_PATH = '/RenderingControl/ctrl'
local RENDERING_CONTROL_EVENT_PATH = '/RenderingControl/evt'
local RENDERING_CONTROL_SERVICE = 'urn:schemas-upnp-org:service:RenderingControl:1'
local IRCC_PATH = '/upnp/control/IRCC'
local IRCC_SERVICE = 'urn:schemas-sony-com:service:IRCC:1'
local IRCC_CATEGORY_CODE = 'AAMAAAEQ' -- from description.xml X_IRCC_CategoryList
-- AVTransport: the receiver's own media renderer. Its GetMediaInfo/
-- GetPositionInfo report the current input, unauthenticated (see 06b_avtransport.lua).
local AVTRANSPORT_PATH = '/AVTransport/ctrl'
local AVTRANSPORT_SERVICE = 'urn:schemas-upnp-org:service:AVTransport:1'

-- GENA (UPnP eventing) config. A short-lived local server socket receives
-- NOTIFY callbacks so volume/mute don't need to be polled at all -- see
-- 08_gena.lua. Subscriptions are renewed well before they expire instead of
-- on every driver tick.
--
-- Confirmed live against the real receiver: it ignores the requested TIMEOUT
-- and always grants exactly 300s (5 min), regardless of what's asked for.
-- Renewal is still far cheaper than polling volume/mute every few seconds --
-- one lightweight SUBSCRIBE roughly every 4 minutes vs. two SOAP calls every
-- poll cycle -- and updates arrive instantly instead of up to a poll-interval
-- late. See PROTOCOL.md.
local GENA_CALLBACK_PORT = 0 -- 0 = OS-assigned ephemeral port (see CreateServer)
local GENA_REQUESTED_TIMEOUT_SEC = 1800
local GENA_RENEW_MARGIN_SEC = 60

-- Property-derived config (populated by ApplyProperty(), see properties module).
local CONTROL_METHOD = 'Network' -- 'Network' | 'IR' | 'Network + IR'
local IP_ADDRESS = ''
local CERS_DEVICE_NAME = 'Control4'
local CERS_DEVICE_ID = ''
local STATUS_POLL_INTERVAL_MS = 30000
local DEBUGPRINT = false

-- Runtime state.
local DRIVER_DESTROYING = false
local LATE_INIT_DONE = false
local ACTIVE_TRANSFERS = {} -- in-flight C4:url() transfers, cancelled on teardown
local STATUS_POLL_TIMER = nil
local INPUT_STEP_TIMER = nil
local VOL_RAMP_TIMER = nil
local IR_RAMP_CODE = nil -- IR code id being held by SendIRStart, if any

local LAST_KNOWN_POWER = nil -- true/false/nil (unknown)
local LAST_KNOWN_VOLUME = nil
local LAST_KNOWN_MUTE = nil
local LAST_KNOWN_INPUT = nil
local CERS_REGISTERED = false
local CERS_REGISTER_IN_PROGRESS = false

-- GENA subscription runtime state.
local GENA_SERVER_PORT = nil
local GENA_SERVER_ACTIVE = false
local GENA_SERVER_REQUESTED = false
local GENA_SID = nil
local GENA_RENEW_TIMER = nil
local GENA_NOTIFY_BUFFERS = {} -- per-connection-handle partial HTTP request buffers
