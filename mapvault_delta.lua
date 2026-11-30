--[[ MAPVAULT v2 - Salin & Impor Map untuk Delta Executor
Satu file, tanpa dependensi. Jalankan langsung, atau:
  loadstring(game:HttpGet("URL_RAW_KAMU"))()
Fungsi executor yang dipakai: saveinstance, readfile, writefile, listfiles,
makefolder, isfile, getcustomasset, decompile, setscriptsource (opsional).
Hasil tersimpan di folder workspace Delta.
]]

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local TS = game:GetService("TweenService")

local function safeParent()
	local ok, h = pcall(function() return gethui() end)
	if ok and h then return h end
	local ok2, c = pcall(function() return game:GetService("CoreGui") end)
	if ok2 and c then return c end
	return Players.LocalPlayer:WaitForChild("PlayerGui")
end

-- =====================================================================
-- RBXM / RBXL reader (parse, scriptMap, inspect)
-- =====================================================================
local Importer = (function()
	local M = {}
	local byte, sub, unpack, pack = string.byte, string.sub, string.unpack, string.pack

	local function lz4(src)
		local out, o, i, n = {}, 0, 1, #src
		while i <= n do
			local token = byte(src, i); i += 1
			local lit = token // 16
			if lit == 15 then
				local b
				repeat b = byte(src, i); i += 1; lit += b until b ~= 255
			end
			for k = 0, lit - 1 do o += 1; out[o] = byte(src, i + k) end
			i += lit
			if i > n then break end
			local off = byte(src, i) + byte(src, i + 1) * 256; i += 2
			local ml = token % 16
			if ml == 15 then
				local b
				repeat b = byte(src, i); i += 1; ml += b until b ~= 255
			end
			ml += 4
			local st = o - off
			for k = 1, ml do o += 1; out[o] = out[st + k] end
		end
		local parts = {}
		for s = 1, o, 4000 do
			parts[#parts + 1] = string.char(table.unpack(out, s, math.min(s + 3999, o)))
		end
		return table.concat(parts)
	end

	local function newReader(s) return {s = s, p = 1} end
	local function u8(r) local v = byte(r.s, r.p); r.p += 1; return v end
	local function u32(r) local v = unpack("<I4", r.s, r.p); r.p += 4; return v end
	local function str(r) local l = u32(r); local v = sub(r.s, r.p, r.p + l - 1); r.p += l; return v end
	local function zz(v) if v % 2 == 0 then return v // 2 else return -((v + 1) // 2) end end

	local function readU32Arr(r, n)
		local s, base, t = r.s, r.p, {}
		for k = 1, n do
			t[k] = byte(s, base + k - 1) * 16777216 + byte(s, base + n + k - 1) * 65536
				+ byte(s, base + 2 * n + k - 1) * 256 + byte(s, base + 3 * n + k - 1)
		end
		r.p += 4 * n
		return t
	end
	local function readInts(r, n)
		local t = readU32Arr(r, n)
		for k = 1, n do t[k] = zz(t[k]) end
		return t
	end
	local function readFloats(r, n)
		local t = readU32Arr(r, n)
		for k = 1, n do
			local v = t[k]
			t[k] = unpack("<f", pack("<I4", v // 2 + (v % 2) * 2147483648))
		end
		return t
	end
	local function readRefs(r, n)
		local t = readInts(r, n)
		for k = 2, n do t[k] += t[k - 1] end
		return t
	end

	local function chunks(data, fn)
		assert(sub(data, 1, 8) == "<roblox!", "Bukan file RBXM/RBXL biner yang valid")
		local p = 33
		while p <= #data do
			local name = sub(data, p, p + 3)
			local cl, ul = unpack("<I4I4", data, p + 4)
			p += 16
			local chunk
			if cl == 0 then chunk = sub(data, p, p + ul - 1); p += ul
			else chunk = lz4(sub(data, p, p + cl - 1)); p += cl end
			if name == "END\0" then break end
			fn(name, newReader(chunk))
		end
	end

	local SCRIPT = {Script = true, LocalScript = true, ModuleScript = true}

	-- hitung script & berapa yang berisi kode (tanpa membuat instance)
	function M.inspect(data)
		local classes, total, withSrc = {}, 0, 0
		chunks(data, function(name, c)
			if name == "INST" then
				local id = u32(c); local cn = str(c); u8(c); local n = u32(c)
				classes[id] = {cn, n}
				if SCRIPT[cn] then total += n end
			elseif name == "PROP" then
				local cls = classes[u32(c)]; local pn = str(c); local ty = u8(c)
				if cls and SCRIPT[cls[1]] and pn == "Source" and ty == 1 then
					for _ = 1, cls[2] do if #str(c) > 0 then withSrc += 1 end end
				end
			end
		end)
		return {scripts = total, withSource = withSrc}
	end

	-- peta "path#urutan" -> {class, source} untuk semua script di file
	function M.scriptMap(data)
		local classes, nodes, roots = {}, {}, {}
		chunks(data, function(name, c)
			if name == "INST" then
				local id = u32(c); local cn = str(c); u8(c); local n = u32(c)
				local refs = readRefs(c, n)
				classes[id] = {cn, refs}
				for _, r in ipairs(refs) do nodes[r] = {cls = cn, kids = {}} end
			elseif name == "PROP" then
				local cls = classes[u32(c)]; local pn = str(c); local ty = u8(c)
				if cls and ty == 1 and (pn == "Name" or pn == "Source") then
					for _, r in ipairs(cls[2]) do
						local s = str(c)
						nodes[r][pn == "Name" and "name" or "src"] = s
					end
				end
			elseif name == "PRNT" then
				u8(c)
				local n = u32(c)
				local kids, pars = readRefs(c, n), readRefs(c, n)
				for k = 1, n do
					local ch, pa = nodes[kids[k]], pars[k]
					if ch then
						if pa == -1 or not nodes[pa] then roots[#roots + 1] = ch
						else table.insert(nodes[pa].kids, ch) end
					end
				end
			end
		end)
		local out = {}
		local function walk(list, prefix)
			local seen = {}
			for _, nd in ipairs(list) do
				local nm = nd.name or nd.cls
				seen[nm] = (seen[nm] or 0) + 1
				local key = prefix .. "/" .. nm .. "#" .. seen[nm]
				if nd.src and SCRIPT[nd.cls] then out[key] = {nd.cls, nd.src} end
				walk(nd.kids, key)
			end
		end
		walk(roots, "")
		return out
	end

	local NORMALS = {
    Vector3.new(1, 0, 0), Vector3.new(0, 1, 0), Vector3.new(0, 0, 1),
		Vector3.new(-1, 0, 0), Vector3.new(0, -1, 0), Vector3.new(0, 0, -1),
	}
	local function setEnum(inst, prop, num)
		local cur = inst[prop]
		if typeof(cur) == "EnumItem" then
			for _, it in ipairs(cur.EnumType:GetEnumItems()) do
				if it.Value == num then inst[prop] = it return end
			end
		end
	end
	local RENAME = {Color3uint8 = "Color"}

	-- parser penuh (cadangan jika GetObjects gagal). Return roots, sources
	function M.parse(data, parent)
		local classes, insts, roots, refProps, sources = {}, {}, {}, {}, {}
		chunks(data, function(name, c)
			if name == "INST" then
				local id = u32(c); local cname = str(c); local hasSvc = u8(c); local n = u32(c)
				local refs = readRefs(c, n)
				for _, ref in ipairs(refs) do
					local ok, obj
					if hasSvc == 1 then ok, obj = pcall(game.GetService, game, cname)
					else ok, obj = pcall(Instance.new, cname) end
					if not ok then obj = Instance.new("Folder"); pcall(function() obj.Name = cname end) end
					insts[ref] = obj
				end
				classes[id] = {name = cname, refs = refs}
			elseif name == "PROP" then
				local cls = classes[u32(c)]
				local prop = str(c); local ty = u8(c)
				if not cls then return end
				local refs, n = cls.refs, #cls.refs
				local vals
				if ty == 1 then vals = {}; for k = 1, n do vals[k] = str(c) end
				elseif ty == 2 then vals = {}; for k = 1, n do vals[k] = u8(c) == 1 end
				elseif ty == 3 then vals = readInts(c, n)
				elseif ty == 4 then vals = readFloats(c, n)
				elseif ty == 5 then vals = {}; for k = 1, n do vals[k] = unpack("<d", c.s, c.p); c.p += 8 end
				elseif ty == 6 then
					local a, b = readFloats(c, n), readInts(c, n); vals = {}
					for k = 1, n do vals[k] = UDim.new(a[k], b[k]) end
				elseif ty == 7 then
					local sx, sy, ox, oy = readFloats(c, n), readFloats(c, n), readInts(c, n), readInts(c, n); vals = {}
					for k = 1, n do vals[k] = UDim2.new(sx[k], ox[k], sy[k], oy[k]) end
				elseif ty == 11 then
					local t = readU32Arr(c, n); vals = {}
					for k = 1, n do vals[k] = BrickColor.new(t[k]) end
				elseif ty == 12 then
					local R, G, B = readFloats(c, n), readFloats(c, n), readFloats(c, n); vals = {}
					for k = 1, n do vals[k] = Color3.new(R[k], G[k], B[k]) end
				elseif ty == 13 then
					local X, Y = readFloats(c, n), readFloats(c, n); vals = {}
					for k = 1, n do vals[k] = Vector2.new(X[k], Y[k]) end
				elseif ty == 14 then
					local X, Y, Z = readFloats(c, n), readFloats(c, n), readFloats(c, n); vals = {}
					for k = 1, n do vals[k] = Vector3.new(X[k], Y[k], Z[k]) end
				elseif ty == 16 then
					local rots = {}
					for k = 1, n do
						local id = u8(c)
						if id == 0 then
							rots[k] = {unpack("<fffffffff", c.s, c.p)}; c.p += 36
						else rots[k] = id end
					end
					local X, Y, Z = readFloats(c, n), readFloats(c, n), readFloats(c, n); vals = {}
					for k = 1, n do
						local rt = rots[k]
						if type(rt) == "number" then
							vals[k] = CFrame.fromMatrix(Vector3.new(X[k], Y[k], Z[k]), NORMALS[(rt - 1) // 6 + 1], NORMALS[(rt - 1) % 6 + 1])
						else
							vals[k] = CFrame.new(X[k], Y[k], Z[k], rt[1], rt[2], rt[3], rt[4], rt[5], rt[6], rt[7], rt[8], rt[9])
						end
					end
				elseif ty == 18 then vals = readU32Arr(c, n)
				elseif ty == 19 then vals = readRefs(c, n)
				elseif ty == 26 then
					vals = {}
					local R, G, B = {}, {}, {}
					for k = 1, n do R[k] = u8(c) end
					for k = 1, n do G[k] = u8(c) end
					for k = 1, n do B[k] = u8(c) end
					for k = 1, n do vals[k] = Color3.fromRGB(R[k], G[k], B[k]) end
				end
				if not vals then return end
				local pname = RENAME[prop] or prop
				for k = 1, n do
					local inst = insts[refs[k]]
					if inst then
						if ty == 19 then refProps[#refProps + 1] = {inst, pname, vals[k]}
						elseif ty == 18 then pcall(setEnum, inst, pname, vals[k])
						elseif ty == 1 and pname == "Source" then sources[#sources + 1] = {inst, vals[k]}
						else pcall(function() inst[pname] = vals[k] end) end
					end
				end
			elseif name == "PRNT" then
				u8(c)
				local n = u32(c)
				local kids, pars = readRefs(c, n), readRefs(c, n)
				for k = 1, n do
					local child, par = insts[kids[k]], pars[k]
					if par == -1 then roots[#roots + 1] = child
					elseif insts[par] and child then pcall(function() child.Parent = insts[par] end) end
				end
			end
		end)
		for _, rp in ipairs(refProps) do
			local target = insts[rp[3]]
			if target then pcall(function() rp[1][rp[2]] = target end) end
		end
		for _, root in ipairs(roots) do pcall(function() root.Parent = parent or workspace end) end
		return roots, sources
	end

	return M
end)()

-- =====================================================================
-- Script helpers
-- =====================================================================
local function withTimeout(fn, secs)
	local done, ok, res = false
	task.spawn(function() ok, res = pcall(fn); done = true end)
	local t0 = os.clock()
	while not done and os.clock() - t0 < secs do task.wait(0.05) end
	if not done then return false, "timeout" end
	return ok, res
end

local function getSource(s)
	local ok, src = pcall(function() return s.Source end)
	if ok and type(src) == "string" and #src > 0 then return src end
	if typeof(decompile) == "function" then
		local ok2, d = withTimeout(function() return decompile(s) end, 10)
		if ok2 and type(d) == "string" then
			local head = d:sub(1, 160):lower()
			if not (head:find("decompil") and (head:find("fail") or head:find("error"))) then return d end
		end
	end
	return nil
end

local function setSource(inst, src)
	if typeof(setscriptsource) == "function" and pcall(setscriptsource, inst, src) then return true end
	if typeof(sethiddenproperty) == "function" and pcall(sethiddenproperty, inst, "Source", src) then return true end
	return (pcall(function() inst.Source = src end))
end

local function runScript(inst, src)
	local fn = loadstring(src, "=" .. inst.Name)
	if not fn then return false end
	local base = (getfenv and getfenv()) or _G
	pcall(setfenv, fn, setmetatable({script = inst}, {__index = base}))
	task.spawn(fn)
	return true
end

local function clean(s) return ((s:gsub("[^%w%-_ ]", "_"))) end
local function fmtTime(t) return string.format("%02d:%02d", math.floor(t / 60), math.floor(t % 60)) end

local function keyed(list, prefix, out)
	local seen = {}
	for _, inst in ipairs(list) do
		local nm = inst.Name
		seen[nm] = (seen[nm] or 0) + 1
		local key = prefix .. "/" .. nm .. "#" .. seen[nm]
		out[key] = inst
		keyed(inst:GetChildren(), key, out)
	end
end

local function backupScripts(folder, items)
	if typeof(makefolder) ~= "function" or typeof(writefile) ~= "function" then return 0 end
	pcall(makefolder, folder)
	local manifest, n = {}, 0
	for i, it in ipairs(items) do
		local line
		if it.src and #it.src > 0 then
			local fn = string.format("%s/%04d_%s.lua", folder, i, clean(it.inst.Name))
			if pcall(writefile, fn, it.src) then n += 1; line = fn end
		end
		manifest[#manifest + 1] = string.format("%s | %s | %s | %s", line or "-", it.path, it.class, it.status)
	end
	pcall(writefile, folder .. "/_manifest.txt", table.concat(manifest, "\n"))
	return n
end

-- =====================================================================
-- UI toolkit
-- =====================================================================
local P = {
	bg = Color3.fromRGB(12, 14, 22), panel = Color3.fromRGB(19, 22, 34), card = Color3.fromRGB(26, 30, 46),
	card2 = Color3.fromRGB(35, 40, 62), line = Color3.fromRGB(48, 55, 82),
	a1 = Color3.fromRGB(124, 92, 255), a2 = Color3.fromRGB(0, 205, 255),
	txt = Color3.fromRGB(236, 239, 250), mut = Color3.fromRGB(140, 149, 178),
	good = Color3.fromRGB(80, 220, 150), bad = Color3.fromRGB(255, 100, 120), warn = Color3.fromRGB(255, 190, 80),
}
local F = {b = Enum.Font.GothamBold, m = Enum.Font.GothamMedium, r = Enum.Font.Gotham, c = Enum.Font.Code}
local XL = Enum.TextXAlignment.Left

local function tween(o, t, props)
	TS:Create(o, TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
end
local function new(cls, props, parent)
	local o = Instance.new(cls)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function round(o, r) new("UICorner", {CornerRadius = UDim.new(0, r or 10)}, o) return o end
local function outline(o, c, t) new("UIStroke", {Color = c or P.line, Thickness = t or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}, o) end
local function grad(o, rot) new("UIGradient", {Color = ColorSequence.new(P.a1, P.a2), Rotation = rot or 0}, o) end
local function txt(parent, t, size, color, font, pos, sz)
	return new("TextLabel", {
		BackgroundTransparency = 1, Text = t, TextSize = size, TextColor3 = color or P.txt, Font = font or F.r,
		TextXAlignment = XL, TextTruncate = Enum.TextTruncate.AtEnd,
		Position = pos or UDim2.new(), Size = sz or UDim2.new(1, 0, 1, 0),
	}, parent)
end
local function btn(parent, t, pos, sz, primary)
	local b = new("TextButton", {
		Text = t, TextSize = 13, Font = F.b, TextColor3 = P.txt, AutoButtonColor = false,
		BackgroundColor3 = primary and Color3.new(1, 1, 1) or P.card2, Position = pos, Size = sz,
	}, parent)
	round(b, 10)
	if primary then grad(b, 20) else outline(b) end
	b.MouseEnter:Connect(function() tween(b, 0.12, {BackgroundTransparency = 0.15}) end)
	b.MouseLeave:Connect(function() tween(b, 0.12, {BackgroundTransparency = 0}) end)
	return b
end
local function switch(parent, y, label, default)
	local row = new("Frame", {BackgroundTransparency = 1, Position = UDim2.new(0, 12, 0, y), Size = UDim2.new(1, -24, 0, 30)}, parent)
	txt(row, label, 13, P.txt, F.m, UDim2.new(), UDim2.new(1, -56, 1, 0))
	local track = new("TextButton", {
		Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.new(0, 42, 0, 22), BackgroundColor3 = P.card2,
	}, row)
	round(track, 11)
	local knob = round(new("Frame", {Size = UDim2.new(0, 16, 0, 16), Position = UDim2.new(0, 3, 0.5, -8), BackgroundColor3 = P.txt}, track), 8)
	local st = {on = default}
	local function paint()
		tween(knob, 0.15, {Position = st.on and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)})
		tween(track, 0.15, {BackgroundColor3 = st.on and P.a1 or P.card2})
	end
	paint()
	track.MouseButton1Click:Connect(function() st.on = not st.on; paint() end)
	return st
end
local function progressBar(parent, pos, sz)
	local bg = round(new("Frame", {BackgroundColor3 = P.bg, Position = pos, Size = sz}, parent), 6)
	local fill = round(new("Frame", {BackgroundColor3 = Color3.new(1, 1, 1), Size = UDim2.new(0, 0, 1, 0)}, bg), 6)
	grad(fill)
	return function(p) tween(fill, 0.25, {Size = UDim2.new(math.clamp(p, 0, 1), 0, 1, 0)}) end
end
local function column(parent, pos, sz)
	local sf = new("ScrollingFrame", {
		BackgroundTransparency = 1, BorderSizePixel = 0, Position = pos, Size = sz,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ScrollBarThickness = 3,
	}, parent)
	new("UIListLayout", {Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder}, sf)
	return sf
end
local function card(col, h)
	local f = round(new("Frame", {BackgroundColor3 = P.card, Size = UDim2.new(1, -6, 0, h), LayoutOrder = #col:GetChildren()}, col), 12)
	outline(f)
	return f
end
local function escRich(s) return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")) end
local function logBox(parent)
	local sf = new("ScrollingFrame", {
		BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.new(0, 10, 0, 10), Size = UDim2.new(1, -20, 1, -20),
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ScrollBarThickness = 3,
	}, parent)
	local lbl = new("TextLabel", {
		BackgroundTransparency = 1, RichText = true, TextWrapped = true, TextXAlignment = XL, TextYAlignment = Enum.TextYAlignment.Top,
		AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), Font = F.c, TextSize = 12, TextColor3 = P.mut, Text = "",
	}, sf)
	local lines, colors = {}, {ok = "#50dc96", err = "#ff6478", warn = "#ffbe50", info = "#8c95b2"}
	local api = {}
	function api.add(msg, kind)
		lines[#lines + 1] = string.format('<font color="%s">%s</font>', colors[kind or "info"], escRich(msg))
		if #lines > 80 then table.remove(lines, 1) end
		lbl.Text = table.concat(lines, "\n")
		task.defer(function() sf.CanvasPosition = Vector2.new(0, 1e6) end)
	end
	function api.clear() lines = {}; lbl.Text = "" end
	return api
end

-- =====================================================================
-- Window
-- =====================================================================
local host = safeParent()
local old = host:FindFirstChild("MapVaultUI")
if old then old:Destroy() end
local gui = new("ScreenGui", {Name = "MapVaultUI", ResetOnSpawn = false, DisplayOrder = 999, IgnoreGuiInset = true}, host)

local main = round(new("Frame", {
	BackgroundColor3 = P.bg, AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0.72, 0.86), ClipsDescendants = true,
}, gui), 16)
outline(main, P.line, 1.5)

local top = new("Frame", {BackgroundColor3 = P.panel, Size = UDim2.new(1, 0, 0, 48)}, main)
local mark = round(new("Frame", {BackgroundColor3 = Color3.new(1, 1, 1), Position = UDim2.new(0, 14, 0.5, -11), Size = UDim2.new(0, 22, 0, 22)}, top), 7)
grad(mark, 45)
txt(top, "MAPVAULT", 15, P.txt, F.b, UDim2.new(0, 46, 0, 6), UDim2.new(0.4, 0, 0, 20))
txt(top, "salin & impor map, script tetap utuh", 10, P.mut, F.r, UDim2.new(0, 46, 0, 25), UDim2.new(0.5, 0, 0, 14))
local bClose = btn(top, "X", UDim2.new(1, -44, 0.5, -15), UDim2.new(0, 32, 0, 30))
local bMin = btn(top, "-", UDim2.new(1, -82, 0.5, -15), UDim2.new(0, 32, 0, 30))

local pill = round(new("TextButton", {
	Text = "MV", TextSize = 13, Font = F.b, TextColor3 = P.txt, BackgroundColor3 = Color3.new(1, 1, 1), AutoButtonColor = false,
	Position = UDim2.new(0, 14, 0, 70), Size = UDim2.new(0, 46, 0, 46), Visible = false,
}, gui), 23)
grad(pill, 45)
bMin.MouseButton1Click:Connect(function() main.Visible = false; pill.Visible = true end)
pill.MouseButton1Click:Connect(function() main.Visible = true; pill.Visible = false end)
bClose.MouseButton1Click:Connect(function() gui:Destroy() end)

-- drag lewat top bar
local dragging, ds, sp
local function isPtr(i) return i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 end
top.InputBegan:Connect(function(i) if isPtr(i) then dragging = true; ds = i.Position; sp = main.Position end end)
local c1 = UIS.InputChanged:Connect(function(i)
	if dragging and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
		local d = i.Position - ds
		main.Position = UDim2.new(sp.X.Scale, sp.X.Offset + d.X, sp.Y.Scale, sp.Y.Offset + d.Y)
	end
end)
local c2 = UIS.InputEnded:Connect(function(i) if isPtr(i) then dragging = false end end)
gui.Destroying:Connect(function() c1:Disconnect(); c2:Disconnect() end)

-- sidebar + pages
local side = new("Frame", {BackgroundColor3 = P.panel, Position = UDim2.new(0, 0, 0, 48), Size = UDim2.new(0, 108, 1, -48)}, main)
local content = new("Frame", {BackgroundTransparency = 1, Position = UDim2.new(0, 116, 0, 56), Size = UDim2.new(1, -124, 1, -64)}, main)
local pages, navs = {}, {}
local function addPage(key, label, y)
	local pg = new("Frame", {BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), Visible = false}, content)
	pages[key] = pg
	local b = btn(side, label, UDim2.new(0, 10, 0, y), UDim2.new(1, -20, 0, 40))
	navs[key] = b
	b.MouseButton1Click:Connect(function()
		for k, p in pairs(pages) do
			p.Visible = k == key
			navs[k].BackgroundColor3 = k == key and P.a1 or P.card2
		end
	end)
	return pg
end
local pgCopy = addPage("copy", "Salin", 14)
local pgImp = addPage("imp", "Impor", 60)
local pgScr = addPage("scr", "Script", 106)
txt(side, "v2.0", 10, P.mut, F.m, UDim2.new(0, 14, 1, -24), UDim2.new(1, -20, 0, 16))

-- =====================================================================
-- State
-- =====================================================================
local names = {"Workspace", "Lighting", "MaterialService", "ReplicatedFirst", "ReplicatedStorage",
	"StarterGui", "StarterPack", "StarterPlayer", "SoundService", "Teams", "TextChatService", "Chat",
	"Players", "ServerScriptService", "ServerStorage"}
local svcs, selected, counts = {}, {}, {}
for _, n in ipairs(names) do
	local ok, s = pcall(game.GetService, game, n)
	if ok and s then
		svcs[#svcs + 1] = {name = n, inst = s}
		selected[n] = n ~= "Players"
	end
end
local audit = {items = {}, total = 0, ok = 0, empty = 0, fail = 0}

-- =====================================================================
-- PAGE: Salin
-- =====================================================================
local L = new("Frame", {BackgroundTransparency = 1, Size = UDim2.new(0.42, -6, 1, 0)}, pgCopy)
local bAll = btn(L, "Semua", UDim2.new(0, 0, 0, 0), UDim2.new(1 / 3, -4, 0, 30))
local bNone = btn(L, "Kosong", UDim2.new(1 / 3, 2, 0, 0), UDim2.new(1 / 3, -4, 0, 30))
local bScan = btn(L, "Scan", UDim2.new(2 / 3, 4, 0, 0), UDim2.new(1 / 3, -4, 0, 30))
local svcList = new("ScrollingFrame", {
	BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.new(0, 0, 0, 38), Size = UDim2.new(1, 0, 1, -38),
	AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ScrollBarThickness = 3,
}, L)
new("UIListLayout", {Padding = UDim.new(0, 6)}, svcList)

local R = column(pgCopy, UDim2.new(0.42, 6, 0, 0), UDim2.new(0.58, -6, 1, 0))
local statRow = new("Frame", {BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 54), LayoutOrder = 1}, R)
local function stat(i, title)
	local f = round(new("Frame", {BackgroundColor3 = P.card, Position = UDim2.new((i - 1) / 3, i == 1 and 0 or 3, 0, 0), Size = UDim2.new(1 / 3, -4, 1, 0)}, statRow), 12)
	outline(f)
	txt(f, title, 10, P.mut, F.b, UDim2.new(0, 10, 0, 6), UDim2.new(1, -10, 0, 14))
	return txt(f, "0", 18, P.txt, F.b, UDim2.new(0, 10, 0, 22), UDim2.new(1, -10, 0, 26))
end
local vSel, vItem, vScr = stat(1, "TERPILIH"), stat(2, "ITEM"), stat(3, "SCRIPT")

local nameCard = card(R, 68)
txt(nameCard, "NAMA FILE", 10, P.mut, F.b, UDim2.new(0, 12, 0, 8), UDim2.new(1, -24, 0, 14))
local nameBox = round(new("TextBox", {
	Text = "MapCopy", PlaceholderText = "Nama map", TextSize = 14, Font = F.m, TextColor3 = P.txt, PlaceholderColor3 = P.mut,
	BackgroundColor3 = P.bg, ClearTextOnFocus = false, TextXAlignment = XL,
	Position = UDim2.new(0, 12, 0, 28), Size = UDim2.new(1, -24, 0, 30),
}, nameCard), 8)
new("UIPadding", {PaddingLeft = UDim.new(0, 10)}, nameBox)

local optCard = card(R, 118)
local oDecomp = switch(optCard, 6, "Decompile script", true)
local oBackup = switch(optCard, 40, "Cadangkan script ke file", true)
local oNil = switch(optCard, 74, "Sertakan nil instances", false)

local stCard = card(R, 86)
local stText = txt(stCard, "Siap. Pilih service lalu tekan Mulai Salin.", 12, P.txt, F.m, UDim2.new(0, 12, 0, 8), UDim2.new(1, -24, 0, 18))
local setP = progressBar(stCard, UDim2.new(0, 12, 0, 40), UDim2.new(1, -24, 0, 10))
local pctL = txt(stCard, "0%", 11, P.mut, F.b, UDim2.new(0, 12, 0, 58), UDim2.new(0.5, 0, 0, 18))
local timeL = txt(stCard, "00:00", 11, P.mut, F.b, UDim2.new(0.5, 0, 0, 58), UDim2.new(0.5, -12, 0, 18))
timeL.TextXAlignment = Enum.TextXAlignment.Right
local function progress(p) setP(p); pctL.Text = math.floor(p * 100) .. "%" end

local bStart = btn(R, "MULAI SALIN", UDim2.new(), UDim2.new(1, -6, 0, 46), true)
bStart.LayoutOrder = 5
local logCard = card(R, 170)
logCard.LayoutOrder = 6
local logC = logBox(logCard)

local function refreshStats()
	local n, it, sc = 0, 0, 0
	for _, s in ipairs(svcs) do
		if selected[s.name] then
			n += 1
			local c = counts[s.name]
			if c then it += c[1]; sc += c[2] end
		end
	end
	vSel.Text = n .. "/" .. #svcs
	vItem.Text = tostring(it)
	vScr.Text = tostring(sc)
end

for _, s in ipairs(svcs) do
	local row = round(new("Frame", {BackgroundColor3 = P.card, Size = UDim2.new(1, -6, 0, 54)}, svcList), 12)
	outline(row)
	txt(row, s.name, 14, P.txt, F.b, UDim2.new(0, 12, 0, 8), UDim2.new(1, -56, 0, 20))
	s.count = txt(row, "memindai...", 11, P.mut, F.r, UDim2.new(0, 12, 0, 29), UDim2.new(1, -56, 0, 16))
	local dot = round(new("TextButton", {
		Text = "", AutoButtonColor = false, AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0),
		Size = UDim2.new(0, 24, 0, 24), BackgroundColor3 = selected[s.name] and P.a1 or P.card2,
	}, row), 12)
	dot.MouseButton1Click:Connect(function()
		selected[s.name] = not selected[s.name]
		tween(dot, 0.15, {BackgroundColor3 = selected[s.name] and P.a1 or P.card2})
		refreshStats()
	end)
	s.dot = dot
end
local function setAll(v)
	for _, s in ipairs(svcs) do
		selected[s.name] = v
		tween(s.dot, 0.15, {BackgroundColor3 = v and P.a1 or P.card2})
	end
	refreshStats()
end
bAll.MouseButton1Click:Connect(function() setAll(true) end)
bNone.MouseButton1Click:Connect(function() setAll(false) end)

local scanning = false
local function scan()
	if scanning then return end
	scanning = true
	for _, s in ipairs(svcs) do
		local n, sc = 0, 0
		local ok, d = pcall(function() return s.inst:GetDescendants() end)
		if ok then
			n = #d
			for i, v in ipairs(d) do
				if v:IsA("LuaSourceContainer") then sc += 1 end
				if i % 3000 == 0 then task.wait() end
			end
		end
		counts[s.name] = {n, sc}
		if n == 0 and (s.name == "ServerScriptService" or s.name == "ServerStorage") then
			s.count.Text = "kosong (server-only, tidak terlihat dari client)"
		else
			s.count.Text = n == 0 and "kosong" or (n .. " item, " .. sc .. " script")
		end
		refreshStats()
	end
	scanning = false
end
bScan.MouseButton1Click:Connect(function() task.spawn(scan) end)
task.spawn(scan)

-- =====================================================================
-- PAGE: Script (audit)
-- =====================================================================
local scrTop = round(new("Frame", {BackgroundColor3 = P.card, Size = UDim2.new(1, 0, 0, 52)}, pgScr), 12)
outline(scrTop)
local bAudit = btn(scrTop, "Audit sekarang", UDim2.new(0, 10, 0.5, -16), UDim2.new(0, 140, 0, 32), true)
local audLabel = txt(scrTop, "Belum ada audit. Cek apakah isi script bisa dibaca.", 12, P.mut, F.m, UDim2.new(0, 160, 0, 0), UDim2.new(1, -170, 1, 0))
local audList = new("ScrollingFrame", {
	BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.new(0, 0, 0, 60), Size = UDim2.new(1, 0, 1, -60),
	AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ScrollBarThickness = 3,
}, pgScr)
new("UIListLayout", {Padding = UDim.new(0, 4)}, audList)

local function renderAudit()
	for _, c in ipairs(audList:GetChildren()) do if c:IsA("Frame") then c:Destroy() end end
	local colors = {ok = P.good, empty = P.warn, fail = P.bad}
	for i, it in ipairs(audit.items) do
		if i > 300 then break end
		local row = round(new("Frame", {BackgroundColor3 = P.card, Size = UDim2.new(1, -6, 0, 32)}, audList), 8)
		round(new("Frame", {BackgroundColor3 = colors[it.status], Position = UDim2.new(0, 10, 0.5, -5), Size = UDim2.new(0, 10, 0, 10)}, row), 5)
		txt(row, it.path, 12, P.txt, F.m, UDim2.new(0, 30, 0, 0), UDim2.new(1, -140, 1, 0))
		local st = txt(row, it.class .. "  " .. it.status, 11, P.mut, F.r, UDim2.new(1, -110, 0, 0), UDim2.new(0, 100, 1, 0))
		st.TextXAlignment = Enum.TextXAlignment.Right
	end
end

local function runAudit(onProgress)
	audit = {items = {}, total = 0, ok = 0, empty = 0, fail = 0}
	local list = {}
	for _, s in ipairs(svcs) do
		if selected[s.name] then
			local ok, d = pcall(function() return s.inst:GetDescendants() end)
			if ok then for _, v in ipairs(d) do if v:IsA("LuaSourceContainer") then list[#list + 1] = v end end end
		end
	end
	for i, inst in ipairs(list) do
		local src = getSource(inst)
		local status = src and (#src > 0 and "ok" or "empty") or "fail"
		local okp, path = pcall(function() return inst:GetFullName() end)
		audit.items[#audit.items + 1] = {inst = inst, path = okp and path or inst.Name, class = inst.ClassName, src = src, status = status}
		audit[status] += 1
		if onProgress then onProgress(i / #list) end
		if i % 4 == 0 then task.wait() end
	end
	audit.total = #list
	audLabel.Text = string.format("%d script  |  terbaca %d  |  kosong %d  |  gagal %d", audit.total, audit.ok, audit.empty, audit.fail)
	renderAudit()
end

local auditing = false
bAudit.MouseButton1Click:Connect(function()
	if auditing then return end
	auditing = true
	audLabel.Text = "Memeriksa script..."
	task.spawn(function()
		runAudit(function(p) audLabel.Text = "Memeriksa script... " .. math.floor(p * 100) .. "%" end)
		auditing = false
	end)
end)

-- =====================================================================
-- Aksi: Mulai Salin
-- =====================================================================
local busy = false
bStart.MouseButton1Click:Connect(function()
	if busy then return end
	if typeof(saveinstance) ~= "function" then logC.add("Executor ini tidak punya saveinstance.", "err"); return end
	local picked = {}
	for _, s in ipairs(svcs) do if selected[s.name] then picked[#picked + 1] = s.inst end end
	if #picked == 0 then logC.add("Pilih minimal satu service.", "warn"); return end

	busy = true
	logC.clear(); progress(0)
	local base = clean(nameBox.Text ~= "" and nameBox.Text or "MapCopy")
	local fname = base .. ".rbxl"
	local t0, running, saving = os.clock(), true, false
	task.spawn(function()
		while running do
			local t = os.clock() - t0
			timeL.Text = fmtTime(t)
			if saving then progress(0.4 + 0.55 * (1 - math.exp(-t / 30))) end
			task.wait(0.4)
		end
	end)

	task.spawn(function()
		-- 1. audit + cadangan script
		if oBackup.on or oDecomp.on then
			stText.Text = "Memeriksa script..."
			logC.add("Memeriksa isi script di service terpilih...")
			runAudit(function(p) progress(p * 0.4) end)
			logC.add(string.format("Script %d: terbaca %d, kosong %d, gagal %d", audit.total, audit.ok, audit.empty, audit.fail),
				audit.fail > 0 and "warn" or "ok")
			if audit.fail > 0 then
				logC.add("Yang gagal biasanya script server (tidak ada di sisi client) atau gagal didecompile.", "warn")
			end
			if oBackup.on and audit.total > 0 then
				local n = backupScripts(base .. "_scripts", audit.items)
				logC.add(n .. " script dicadangkan ke folder " .. base .. "_scripts", n > 0 and "ok" or "warn")
			end
		end
		progress(0.4)

		-- 2. simpan
		stText.Text = "Menyimpan map... jangan tutup game"
		logC.add("Menyimpan " .. fname .. " ...")
		saving = true
		local function o(extra)
			local t = {ExtraInstances = picked, Decompile = oDecomp.on, DecompileTimeout = 30, NilInstances = oNil.on, ReadMe = false}
			for k, v in pairs(extra) do t[k] = v end
			return t
		end
		local attempts = {
			function() return saveinstance(o({FileName = fname, Mode = "invalid", Binary = true})) end,
			function() return saveinstance(o({FileName = base, Mode = "invalid", Binary = true})) end,
			function() return saveinstance(game, fname, o({})) end,
			function() return saveinstance(o({FileName = fname})) end,
			function() return saveinstance() end,
		}
		local ok, err
		for i, fn in ipairs(attempts) do
			ok, err = pcall(fn)
			if ok then break end
			logC.add("Cara simpan " .. i .. " gagal, mencoba cara lain...", "warn")
		end
		saving = false

		-- 3. verifikasi isi file
		if ok then
			local path
			if typeof(isfile) == "function" then
				for _, p in ipairs({fname, base .. ".rbxl", base}) do
					local a, b = pcall(isfile, p)
					if a and b then path = p break end
				end
			end
			if path then
				local okr, data = pcall(readfile, path)
				logC.add(string.format("File ditemukan: %s (%d KB)", path, okr and #data // 1024 or 0), "ok")
				if okr then
					local okI, info = pcall(Importer.inspect, data)
					if okI then
						if info.scripts == 0 then
							logC.add("Verifikasi: tidak ada script di dalam file.", "warn")
						else
							logC.add(string.format("Verifikasi: %d script di file, %d berisi kode", info.scripts, info.withSource),
								info.withSource < info.scripts and "warn" or "ok")
							if info.withSource < info.scripts then
								logC.add("Sisanya ada di folder cadangan " .. base .. "_scripts.", "warn")
							end
						end
					end
				end
			else
				logC.add("Selesai, tapi file tidak terdeteksi otomatis. Cek folder workspace Delta.", "warn")
			end
			progress(1)
			stText.Text = "Selesai"
		else
			logC.add("Gagal: " .. tostring(err), "err")
			stText.Text = "Gagal menyimpan"
		end
		running = false
		timeL.Text = fmtTime(os.clock() - t0)
		busy = false
	end)
end)

-- =====================================================================
-- PAGE: Impor
-- =====================================================================
local IL = new("Frame", {BackgroundTransparency = 1, Size = UDim2.new(0.42, -6, 1, 0)}, pgImp)
local bRef = btn(IL, "Muat ulang daftar", UDim2.new(0, 0, 0, 0), UDim2.new(1, 0, 0, 30))
local fileList = new("ScrollingFrame", {
	BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.new(0, 0, 0, 38), Size = UDim2.new(1, 0, 1, -38),
	AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), ScrollBarThickness = 3,
}, IL)
new("UIListLayout", {Padding = UDim.new(0, 6)}, fileList)

local IR = column(pgImp, UDim2.new(0.42, 6, 0, 0), UDim2.new(0.58, -6, 1, 0))
local chCard = card(IR, 56)
txt(chCard, "FILE TERPILIH", 10, P.mut, F.b, UDim2.new(0, 12, 0, 8), UDim2.new(1, -24, 0, 14))
local chLabel = txt(chCard, "(belum dipilih)", 14, P.txt, F.b, UDim2.new(0, 12, 0, 26), UDim2.new(1, -24, 0, 22))
local ioCard = card(IR, 118)
local iRestore = switch(ioCard, 6, "Pulihkan isi script", true)
local iBackup = switch(ioCard, 40, "Cadangkan script ke file", true)
local iRun = switch(ioCard, 74, "Jalankan LocalScript", false)
local bCheck = btn(IR, "PERIKSA ISI FILE", UDim2.new(), UDim2.new(1, -6, 0, 40))
bCheck.LayoutOrder = 3
local bImport = btn(IR, "IMPOR KE WORKSPACE", UDim2.new(), UDim2.new(1, -6, 0, 46), true)
bImport.LayoutOrder = 4
local ilCard = card(IR, 190)
ilCard.LayoutOrder = 5
local logI = logBox(ilCard)

local chosen
local function loadFiles()
	for _, c in ipairs(fileList:GetChildren()) do if c:IsA("TextButton") then c:Destroy() end end
	if typeof(listfiles) ~= "function" then logI.add("Executor tidak punya listfiles.", "err"); return end
	local ok, files = pcall(listfiles, "")
	if not ok or type(files) ~= "table" then ok, files = pcall(listfiles, ".") end
	if not ok or type(files) ~= "table" then logI.add("listfiles gagal.", "err"); return end
	local n = 0
	for _, f in ipairs(files) do
		local low = tostring(f):lower()
		if low:match("%.rbxm$") or low:match("%.rbxl$") then
			n += 1
			local b = new("TextButton", {
				Text = "", AutoButtonColor = false, BackgroundColor3 = P.card, Size = UDim2.new(1, -6, 0, 44),
			}, fileList)
			round(b, 12); outline(b)
			txt(b, tostring(f):match("[^/\\]+$") or tostring(f), 13, P.txt, F.m, UDim2.new(0, 12, 0, 0), UDim2.new(1, -24, 1, 0))
			b.MouseButton1Click:Connect(function()
				chosen = f
				chLabel.Text = tostring(f):match("[^/\\]+$") or tostring(f)
			end)
		end
	end
	logI.add(n == 0 and "Tidak ada file .rbxm/.rbxl di folder workspace." or (n .. " file ditemukan. Pilih salah satu."), n == 0 and "warn" or "info")
end
bRef.MouseButton1Click:Connect(loadFiles)
loadFiles()

local function readChosen()
	if not chosen then logI.add("Pilih file dulu.", "warn"); return end
	local ok, data = pcall(readfile, chosen)
	if not ok or type(data) ~= "string" then logI.add("Gagal membaca file: " .. tostring(data), "err"); return end
	return data
end

bCheck.MouseButton1Click:Connect(function()
	local data = readChosen()
	if not data then return end
	local ok, info = pcall(Importer.inspect, data)
	if not ok then logI.add("Gagal memeriksa: " .. tostring(info), "err"); return end
	logI.add(string.format("%d KB | %d script | %d berisi kode", #data // 1024, info.scripts, info.withSource),
		info.scripts > 0 and info.withSource == info.scripts and "ok" or "warn")
	if info.scripts > info.withSource then
		logI.add("Ada script kosong di dalam file ini. Berarti saat disalin kodenya tidak terbaca.", "warn")
	end
end)

local importing = false
bImport.MouseButton1Click:Connect(function()
	if importing then return end
	local data = readChosen()
	if not data then return end
	importing = true
	task.spawn(function()
		logI.add("Mengimpor...")
		local ok, map = pcall(Importer.scriptMap, data)
		if not ok then map = {} end
		local objs
		local okG, res = pcall(function()
			local list = game:GetObjects(getcustomasset(chosen))
			for _, v in ipairs(list) do v.Parent = workspace end
			return list
		end)
		local sources, usedParser = {}, false
		if okG and type(res) == "table" and #res > 0 then
			objs = res
			logI.add(#objs .. " objek diimpor (mesin bawaan Roblox).", "ok")
			local live = {}
			keyed(objs, "", live)
			for key, rec in pairs(map) do
				local inst = live[key]
				if inst and inst:IsA("LuaSourceContainer") then sources[#sources + 1] = {inst, rec[2]} end
			end
		else
			local okP, roots, srcs = pcall(Importer.parse, data, workspace)
			if not okP then
				logI.add("Gagal impor: " .. tostring(roots), "err")
				importing = false
				return
			end
			usedParser = true
			objs, sources = roots, srcs
			logI.add(#roots .. " objek diimpor (parser cadangan).", "ok")
		end

		local withCode = 0
		for _, s in ipairs(sources) do if #s[2] > 0 then withCode += 1 end end
		logI.add(string.format("Script ditemukan di file: %d (berisi kode %d)", #sources, withCode), #sources > 0 and "ok" or "warn")

		if iBackup.on and #sources > 0 then
			local items = {}
			for i, s in ipairs(sources) do
				items[i] = {inst = s[1], src = s[2], path = s[1]:GetFullName(), class = s[1].ClassName, status = #s[2] > 0 and "ok" or "empty"}
			end
			local folder = clean((tostring(chosen):match("[^/\\]+$") or "import"):gsub("%.%w+$", "")) .. "_scripts"
			local n = backupScripts(folder, items)
			logI.add(n .. " script dicadangkan ke folder " .. folder, n > 0 and "ok" or "warn")
		end

		if iRestore.on and #sources > 0 then
			local restored = 0
			for i, s in ipairs(sources) do
				if #s[2] > 0 and setSource(s[1], s[2]) then restored += 1 end
				if i % 50 == 0 then task.wait() end
			end
			logI.add(string.format("Isi script dipulihkan: %d dari %d", restored, withCode), restored == withCode and "ok" or "warn")
			if restored < withCode then
				logI.add("Executor belum bisa mengisi Source. Kode aman di folder cadangan.", "warn")
			end
		end

		if iRun.on then
			local ran = 0
			for _, s in ipairs(sources) do
				if s[1]:IsA("LocalScript") and #s[2] > 0 and runScript(s[1], s[2]) then ran += 1 end
			end
			logI.add(ran .. " LocalScript dijalankan.", ran > 0 and "ok" or "info")
		end
		logI.add("Selesai.", "ok")
		importing = false
	end)
end)

-- halaman awal
navs.copy.BackgroundColor3 = P.a1
pages.copy.Visible = true
