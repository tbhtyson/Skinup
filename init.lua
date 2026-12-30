--[[
skinupload — in-game custom skin uploads, registered through SkinsDB.

Players submit a 64x32 (1.0) or 64x64 (1.8) PNG via URL or base64; on
confirmation it is saved to the world dir, pushed as dynamic media and
registered with SkinsDB — format detection, overlay rendering, previews,
hand items and inventory UI all come from there. Private skins are
auto-assigned to their uploader; public skins are selectable by everyone.

Skin-upload concept by Signal_ (libskinupload, CC0-1.0).
This implementation: CC0-1.0.
]]--

local base_dir = core.get_worldpath() .. "/skinupload"
local textures_dir = base_dir .. "/textures"
local meta_dir = base_dir .. "/meta"
core.mkdir(base_dir)
core.mkdir(textures_dir)
core.mkdir(meta_dir)

-- nil unless this mod is listed in secure.http_mods
local http = core.request_http_api()

-- [playername] = {url, b64, sname, data}
local pending = {}
local FORM = "Skinup:"

-- ---------------------------------------------------------------- validate

local function png_dimensions(data)
	if not data or #data < 24 or data:sub(1, 8) ~= "\137PNG\r\n\26\n" then
		return nil
	end
	local w1, w2, w3, w4, h1, h2, h3, h4 = data:byte(17, 24)
	local width = ((w1 * 256 + w2) * 256 + w3) * 256 + w4
	local height = ((h1 * 256 + h2) * 256 + h3) * 256 + h4
	return width, height
end

local function validate_skin(data)
	if #data > 1024 * 1024 then
		return false, "Image too large (max 1 MB)."
	end
	local w, h = png_dimensions(data)
	if not w then
		return false, "Not a valid PNG file."
	end
	-- SkinsDB's 1.8 overlay splitting uses fixed 64-based coordinates,
	-- so larger skins would register but render misaligned.
	if not ((w == 64 and h == 32) or (w == 64 and h == 64)) then
		return false, ("Skins must be 64x32 or 64x64, got %dx%d."):format(w, h)
	end
	return true
end

-- ---------------------------------------------------------------- formspecs

local function show_upload_form(player, err, prefill)
	prefill = prefill or {}
	local fs = {
		"formspec_version[7]",
		"size[10,8.5]",
		"label[0.5,0.3;Upload a skin (64x32 or 64x64 PNG)]",
	}
	if err then
		fs[#fs + 1] = "hypertext[0.5,0.7;9,1.2;;"
			.. core.formspec_escape(err) .. "]"
	end
	local y = err and 2.0 or 1.2
	fs[#fs + 1] = ("field[0.5,%s;9,0.5;url;Skin URL (direct PNG link, optional):;%s]"):format(
		y, core.formspec_escape(prefill.url or ""))
	fs[#fs + 1] = ("textarea[0.5,%s;9,3.4;b64;Base64-encoded PNG (alternative to URL):;%s]"):format(
		y + 0.9, core.formspec_escape(prefill.b64 or ""))
	fs[#fs + 1] = ("field[0.5,%s;6,0.5;sname;Skin name (optional):;%s]"):format(
		y + 4.6, core.formspec_escape(prefill.sname or ""))
	fs[#fs + 1] = ("button[6.8,%s;2.7,0.8;submit;Check & Preview]"):format(y + 4.5)
	core.show_formspec(player:get_player_name(), FORM .. "upload", table.concat(fs, ""))
end

local function show_preview_form(player, p)
	-- Mirror how SkinsDB actually renders the skin (apply_skin_to_player):
	-- its 4-material model (v10, v18, armor, wielditem). A 64x32 skin goes
	-- in the v10 slot, a 64x64 (1.8 overlay) skin in the v18 slot — a 1.8
	-- skin previewed in the wrong slot looks mangled even though it renders
	-- fine on the player.
	local mesh = "skinsdb_3d_armor_character_5.b3d"
	-- Inline base64 texture, same pattern libskinupload uses for previews.
	-- No closing "]": the engine's [png:] source takes everything after the
	-- colon as base64, so a trailing bracket would corrupt the payload.
	local png_tex = core.formspec_escape("[png:" .. core.encode_base64(p.data))
	local w, h = png_dimensions(p.data)
	local tex
	if w == 64 and h == 64 then
		tex = "blank.png," .. png_tex .. ",blank.png,blank.png"
	else
		tex = png_tex .. ",blank.png,blank.png,blank.png"
	end
	local fs = {
		"formspec_version[7]",
		"size[10,10]",
		"label[0.5,0.3;Preview — does it look right?]",
		("model[0.5,0.8;4,7;preview;%s;%s;0,210;;true;;]"):format(mesh, tex),
		"label[5,1.2;Name: " .. core.formspec_escape(p.sname ~= "" and p.sname or "(auto)") .. "]",
		"label[5,1.9;Author: " .. core.formspec_escape(player:get_player_name()) .. "]",
		"button[5,3.2;4,1;confirm_private;Make Private]",
		"label[5,4.4;Only you can select and wear it.]",
		"button[5,5.2;4,1;confirm_public;Make Public]",
		"label[5,6.4;Everyone can select it.]",
		"button[5,7.6;4,1;cancel;Discard]",
	}
	core.show_formspec(player:get_player_name(), FORM .. "preview", table.concat(fs, ""))
end

-- ---------------------------------------------------------------- storage

local function next_public_id()
	local max_id = 0
	for _, fname in ipairs(core.get_dir_list(textures_dir, false)) do
		local id = tonumber(fname:match("^character%.(%d+)%.png$"))
		if id and id > max_id then
			max_id = id
		end
	end
	return max_id + 1
end

local function commit(player, public)
	local pname = player:get_player_name()
	local p = pending[pname]
	if not (p and p.data) then
		return
	end
	local data = p.data

	local stem
	if public then
		stem = "character." .. next_public_id()
	else
		-- SkinsDB derives the private-skin owner from the filename; dots
		-- in player names would break that.
		if pname:find(".", 1, true) then
			core.chat_send_player(pname,
				"Your name contains a '.', which SkinsDB private-skin naming doesn't support — make it public instead.")
			return
		end
		stem = "player." .. pname
	end
	local fname = stem .. ".png"

	if not core.safe_file_write(textures_dir .. "/" .. fname, data) then
		core.chat_send_player(pname, "Failed to save the skin file.")
		return
	end
	local sname = p.sname ~= "" and p.sname
		or (public and ("Uploaded skin #" .. stem:match("%.(%d+)$")) or (pname .. "'s skin"))
	core.safe_file_write(meta_dir .. "/" .. stem .. ".txt",
		table.concat({ sname, pname, "Unspecified" }, "\n"))

	-- Register with SkinsDB. Hand items can only be registered during mod
	-- load (core.register_node is locked afterwards, and SkinsDB derives the
	-- item name from core.get_current_modname(), which is nil in callbacks),
	-- so for runtime uploads pre-create the skin object and skip the hand
	-- registration. The skin renders fine without the hand item; it appears
	-- after the next restart, when the load-time scan registers it properly.
	local key = stem
	local skin_obj = skins.get(key) or skins.new(key)
	skin_obj.set_hand_from_texture = function() end

	local called, reg_ok, reg_err = pcall(skins.register_skin, textures_dir, fname)
	if not (called and reg_ok) then
		core.log("action", "Skinup: register_skin failed for " .. fname
			.. ": " .. tostring(called and reg_err or reg_ok))
		pending[pname] = nil
		core.close_formspec(pname, FORM .. "preview")
		core.chat_send_player(pname,
			"Skin saved, but registration failed — try again after a restart.")
		return
	end

	local media_ok = core.dynamic_add_media({
		filepath = textures_dir .. "/" .. fname,
		filename = fname,
	}, function(name)
		-- fired for every player once the media is on their client
		if name ~= pname or public then
			return
		end
		local pl = core.get_player_by_name(pname)
		if pl then
			skins.set_player_skin(pl, key)
		end
	end)
	if not media_ok and not public then
		core.log("warning", "Skinup: dynamic_add_media failed for " .. fname)
		skins.set_player_skin(player, key)
	end

	pending[pname] = nil
	core.close_formspec(pname, FORM .. "preview")
	if public then
		core.chat_send_player(pname,
			"Public skin registered — everyone can select it in the skins menu.")
	else
		core.chat_send_player(pname, "Private skin applied. Remove it with /deleteskin.")
	end
end

-- ---------------------------------------------------------------- submission

local function start_submission(player, url, b64, sname)
	local pname = player:get_player_name()
	pending[pname] = { url = url, b64 = b64, sname = sname }

	if url == "" and b64 == "" then
		return show_upload_form(player, "Provide a skin URL or base64 data.")
	end

	if url ~= "" then
		if not http then
			return show_upload_form(player,
				"Server does not permit HTTP requests for this mod (add it to secure.http_mods).",
				pending[pname])
		end
		if not url:match("^https?://") then
			return show_upload_form(player, "URL must start with http:// or https://.", pending[pname])
		end
		http.fetch({ url = url, user_agent = "Skinup" }, function(res)
			local pl = core.get_player_by_name(pname)
			local p = pending[pname]
			if not pl or not p then
				return
			end
			if not res.succeeded then
				return show_upload_form(pl, "Download failed: "
					.. tostring(res.failed_reason or "unknown error"), p)
			end
			if res.code ~= 200 then
				return show_upload_form(pl, "Server returned HTTP " .. res.code .. ".", p)
			end
			local ok, err = validate_skin(res.data)
			if not ok then
				return show_upload_form(pl, err, p)
			end
			p.data = res.data
			show_preview_form(pl, p)
		end)
		return true
	end

	local data = core.decode_base64(b64)
	if not data then
		return show_upload_form(player, "Invalid base64 data.", pending[pname])
	end
	local ok, err = validate_skin(data)
	if not ok then
		return show_upload_form(player, err, pending[pname])
	end
	pending[pname].data = data
	show_preview_form(player, pending[pname])
	return true
end

-- ---------------------------------------------------------------- events

core.register_on_player_receive_fields(function(player, formname, fields)
	if formname ~= FORM .. "upload" and formname ~= FORM .. "preview" then
		return
	end
	local pname = player:get_player_name()

	if formname == FORM .. "upload" then
		if not fields.submit then
			return
		end
		local function trim(s)
			return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
		end
		return start_submission(player, trim(fields.url),
			(trim(fields.b64)):gsub("%s+", ""), trim(fields.sname):sub(1, 64))
	end

	local p = pending[pname]
	if not (p and p.data) then
		return
	end
	if fields.cancel then
		pending[pname] = nil
		core.close_formspec(pname, FORM .. "preview")
		return
	end
	if fields.confirm_private or fields.confirm_public then
		commit(player, fields.confirm_public and true or false)
	end
end)

core.register_on_leaveplayer(function(player)
	pending[player:get_player_name()] = nil
end)

-- Re-register existing skins and preload their textures: SkinsDB applies
-- skins eagerly on join, so media must be ready before that happens.
--[[ Register skins that already exist on disk. This has to happen during
mod load, not in a mods_loaded/after callback: SkinsDB's hand-item
registration needs core.get_current_modname() (only set while a mod script
runs) and core.register_node (only allowed before item definitions are
finalized). Media added here is announced to joining clients, so previously
uploaded skins render correctly from the first join after a restart. ]]--
do
	local ok_scan, scan_err = pcall(function()
		for _, fname in ipairs(core.get_dir_list(textures_dir, false)) do
			if fname:match("^player%.") or fname:match("^character%.") then
				local ok_reg, res, reason = pcall(skins.register_skin, textures_dir, fname)
				if ok_reg and res then
					-- no callback: the engine forbids one at load time, and
					-- nobody is connected yet anyway — the media joins the
					-- announcement sent to joining clients
					core.dynamic_add_media({
						filepath = textures_dir .. "/" .. fname,
						filename = fname,
					})
				else
					core.log("warning", "Skinup: could not register " .. fname
						.. ": " .. tostring(ok_reg and reason or res))
				end
			end
		end
	end)
	if not ok_scan then
		core.log("warning", "Skinup: startup scan failed: " .. tostring(scan_err))
	end
end

-- ---------------------------------------------------------------- commands

core.register_chatcommand("uploadskin", {
	params = "[url]",
	description = "Upload a custom skin (64x32 or 64x64 PNG, via URL or base64)",
	func = function(name, param)
		local player = core.get_player_by_name(name)
		if not player then
			return false, "You must be in a game to upload a skin."
		end
		param = (param or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if param == "" then
			show_upload_form(player)
			return true, "Upload form opened."
		end
		start_submission(player, param, "", "")
		return true, "Checking URL..."
	end,
})

core.register_chatcommand("deleteskin", {
	params = "[skin]",
	description = "Delete your private skin, or any skin with the server privilege",
	func = function(name, param)
		-- accept both the stem ("character.1") and the full filename ("character.1.png")
		local stem = (param or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%.png$", "")
		if stem == "" then
			stem = "player." .. name
		elseif not core.check_player_privs(name, { server = true }) then
			return false, "Deleting other players' skins requires the server privilege."
		end
		if not (stem:match("^player%.[%w_.-]+$") or stem:match("^character%.[%w_.-]+$")) then
			return false, "Invalid skin name."
		end
		local fpath = textures_dir .. "/" .. stem .. ".png"
		local f = io.open(fpath, "r")
		if not f then
			return false, "No such skin: " .. stem
		end
		f:close()

		local player = core.get_player_by_name(name)
		local skin = skins.get(stem)
		if player and skin and skins.get_player_skin(player):get_key() == stem then
			local default = skins.default and skins.get(skins.default)
			if default then
				skins.set_player_skin(player, default)
			end
		end
		os.remove(fpath)
		os.remove(meta_dir .. "/" .. stem .. ".txt")
		return true, "Deleted " .. stem
	end,
})
