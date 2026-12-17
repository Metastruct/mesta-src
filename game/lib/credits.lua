-- Asset credits. Every file under assets/ needs metadata, either
--   <file>.json                 next to the asset, or
--   credits.json                in the same folder, listing the file in "files"
-- Required fields: title, author, license, source_url. Optional: author_url, license_url,
-- download_url, original_url, submitted_by, project, derived_from, modifications, notes.
-- CC0 assets are credited too.
local json = require 'lib.json'

local credits = {}

credits.REQUIRED = { 'title', 'author', 'license', 'source_url' }

local fs = lovr.filesystem

local function readJson(path)
  local text = fs.read(path)
  if not text then return nil, 'cannot read' end
  local ok, v = pcall(json.decode, text)
  if not ok then return nil, v end
  if type(v) ~= 'table' then return nil, 'not an object' end
  return v
end

local function walk(dir, out)
  for _, item in ipairs(fs.getDirectoryItems(dir)) do
    local path = dir .. '/' .. item
    if fs.isDirectory(path) then walk(path, out)
    elseif fs.isFile(path) then out[#out + 1] = path end
  end
  return out
end

-- returns entries { file, meta, metaPath } sorted by file, and problems { string }
function credits.scan(root)
  root = root or 'assets'
  local files = walk(root, {})
  table.sort(files)
  local isFile = {}
  for _, f in ipairs(files) do isFile[f] = true end

  local entries, problems = {}, {}
  local folderMeta = {}   -- dir -> { meta, listed = set } | false
  local usedMeta = {}

  local function folder(dir)
    if folderMeta[dir] == nil then
      local path = dir .. '/credits.json'
      if isFile[path] then
        local meta, err = readJson(path)
        if not meta then
          problems[#problems + 1] = path .. ': ' .. err
          folderMeta[dir] = false
        else
          local listed = {}
          if type(meta.files) ~= 'table' then
            problems[#problems + 1] = path .. ': needs a "files" list'
          else
            for _, f in ipairs(meta.files) do
              if type(f) ~= 'string' then
                problems[#problems + 1] = path .. ': "files" entries must be strings'
              elseif f:find('[/\\]') then
                problems[#problems + 1] = path .. ': may only list files in its own folder: ' .. f
              else
                listed[f] = true
                if not isFile[dir .. '/' .. f] then problems[#problems + 1] = path .. ': lists missing file ' .. f end
              end
            end
          end
          folderMeta[dir] = { meta = meta, listed = listed, path = path }
        end
      else
        folderMeta[dir] = false
      end
    end
    return folderMeta[dir]
  end

  for _, file in ipairs(files) do
    local name = file:match('[^/]+$')
    local dir = file:match('^(.*)/[^/]+$')
    if name == 'credits.json' then
      folder(dir)
    elseif name:match('%.json$') and isFile[file:sub(1, -6)] then
      -- sidecar metadata, handled with its asset
    elseif name:match('%.%w+%.json$') then
      -- sidecar of an asset that is not here (e.g. a git-ignored model built locally): still check it
      local meta, err = readJson(file)
      if not meta then problems[#problems + 1] = file .. ': ' .. err
      else
        for _, k in ipairs(credits.REQUIRED) do
          if type(meta[k]) ~= 'string' or meta[k] == '' then problems[#problems + 1] = string.format('%s: missing "%s"', file, k) end
        end
      end
    else
      local meta, metaPath
      if isFile[file .. '.json'] then
        metaPath = file .. '.json'
        local err
        meta, err = readJson(metaPath)
        if not meta then problems[#problems + 1] = metaPath .. ': ' .. err end
      else
        local f = folder(dir)
        if f and f.listed[name] then meta, metaPath = f.meta, f.path end
      end
      if meta then
        usedMeta[metaPath] = true
        for _, k in ipairs(credits.REQUIRED) do
          if type(meta[k]) ~= 'string' or meta[k] == '' then
            problems[#problems + 1] = string.format('%s: missing "%s"', metaPath, k)
          end
        end
        entries[#entries + 1] = { file = file, meta = meta, metaPath = metaPath }
      elseif not (metaPath and not meta) then
        problems[#problems + 1] = file .. ': no credits (add ' .. name .. '.json or list it in credits.json)'
      end
    end
  end
  return entries, problems
end

-- the game's assets/ plus every addon's assets/ folder
function credits.scanAll()
  local entries, problems = credits.scan('assets')
  if fs.isDirectory('addons') then
    local names = fs.getDirectoryItems('addons')
    table.sort(names)
    for _, a in ipairs(names) do
      local dir = 'addons/' .. a .. '/assets'
      if fs.isDirectory(dir) then
        local e, p = credits.scan(dir)
        for _, x in ipairs(e) do entries[#entries + 1] = x end
        for _, x in ipairs(p) do problems[#problems + 1] = x end
      end
    end
  end
  return entries, problems
end

-- one line per distinct metadata file
function credits.lines(entries)
  local out, seen = {}, {}
  for _, e in ipairs(entries) do
    if not seen[e.metaPath] then
      seen[e.metaPath] = true
      local m = e.meta
      local function field(k) return type(m[k]) == 'string' and m[k] or '?' end
      local by = field('author') .. (type(m.submitted_by) == 'string' and (' (via ' .. m.submitted_by .. ')') or '')
      local where = e.metaPath:gsub('%.json$', ''):gsub('/credits$', '/')
      out[#out + 1] = string.format('%s - "%s" by %s, %s, %s', where, field('title'), by, field('license'), field('source_url'))
    end
  end
  return out
end

return credits
