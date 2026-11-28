-- Persistencia Hibrida v4: Multi-Abas + Undo/Redo + Merges + Estrutura + RAM + VHD + NDB Zlib
require("ndb.lua");
require("vhd.lua");
require("firecast.lua");
local Serializer = require("utils.serializer.dlua");

SpreadsheetStorage = {};

SpreadsheetStorage.DEFAULT_ROWS = 45;
SpreadsheetStorage.DEFAULT_COLS = 15;
SpreadsheetStorage.DEFAULT_COL_WIDTH = 104;
SpreadsheetStorage.CACHE_DIR = "/sheets_cache";
SpreadsheetStorage.MAX_UNDO = 30;

local memCache = {};
local listeners = {};
local undoStacks = {};
local redoStacks = {};

local function deepCopy2D(src)
    local out = {};
    if type(src) ~= "table" then return out; end;
    for r, row in pairs(src) do
        if type(row) == "table" then
            local newRow = {};
            for c, v in pairs(row) do
                if type(v) == "table" then
                    local t = {};
                    for k2, v2 in pairs(v) do t[k2] = v2; end;
                    newRow[c] = t;
                else
                    newRow[c] = v;
                end;
            end;
            if next(newRow) ~= nil then
                out[r] = newRow;
            end;
        end;
    end;
    return out;
end;

local function deepCopy1D(src)
    local out = {};
    if type(src) ~= "table" then return out; end;
    for k, v in pairs(src) do out[k] = v; end;
    return out;
end;

local function deepCopyMerges(src)
    local out = {};
    if type(src) ~= "table" then return out; end;
    for i = 1, #src do
        local m = src[i];
        out[i] = { r1 = m.r1, c1 = m.c1, r2 = m.r2, c2 = m.c2 };
    end;
    return out;
end;

local function notifyListeners(uid, sourceTag)
    local list = listeners[uid];
    if list == nil then return; end;
    for fn, _ in pairs(list) do
        pcall(fn, sourceTag);
    end;
end;

function SpreadsheetStorage.getSheetUID(sheet)
    if sheet == nil then return "default"; end;

    if Firecast ~= nil and Firecast.getPersonagemDe ~= nil then
        local ok, p = pcall(Firecast.getPersonagemDe, sheet);
        if ok and p ~= nil and p.codigoInterno ~= nil then
            return "char_" .. tostring(p.codigoInterno);
        end;
    end;

    if sheet.uid == nil or sheet.uid == "" then
        local tick = (System and System.getTickCount and System.getTickCount()) or 0;
        math.randomseed(os.time() + tick);
        sheet.uid = tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999));
    end;
    return tostring(sheet.uid);
end;

function SpreadsheetStorage.addListener(sheet, fn)
    if sheet == nil or type(fn) ~= "function" then return; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    if listeners[uid] == nil then listeners[uid] = {}; end;
    listeners[uid][fn] = true;
end;

function SpreadsheetStorage.removeListener(sheet, fn)
    if sheet == nil or fn == nil then return; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    if listeners[uid] ~= nil then
        listeners[uid][fn] = nil;
    end;
end;

local function getVHDPath(uid)
    return SpreadsheetStorage.CACHE_DIR .. "/" .. uid .. ".dat";
end;

local function ensureVHDDir()
    if not VHD.directoryExists(SpreadsheetStorage.CACHE_DIR) then
        VHD.forceDirectory(SpreadsheetStorage.CACHE_DIR);
    end;
end;

local function newEmptyTab(name)
    return {
        name = name or "Planilha1",
        maxRow = SpreadsheetStorage.DEFAULT_ROWS,
        maxCol = SpreadsheetStorage.DEFAULT_COLS,
        cells = {},
        formats = {},
        colWidths = {},
        merges = {}
    };
end;

local function newEmptyData()
    return {
        baseRev = 0,
        rev = 0,
        activeTab = 1,
        tabs = { newEmptyTab("Planilha1") },
        theme = "dark",
        customRenderRows = nil,
        customRenderCols = nil,
        dirty = false,
        dirtyCells = {},
        dimsDirty = false
    };
end;

local function normalizeData(data)
    if type(data) ~= "table" then return newEmptyData(); end;
    if type(data.tabs) ~= "table" or #data.tabs == 0 then
        local tab = newEmptyTab("Planilha1");
        tab.cells = data.cells or {};
        tab.formats = data.formats or {};
        tab.colWidths = data.colWidths or {};
        tab.merges = data.merges or {};
        tab.maxRow = math.max(data.maxRow or 0, SpreadsheetStorage.DEFAULT_ROWS);
        tab.maxCol = math.max(data.maxCol or 0, SpreadsheetStorage.DEFAULT_COLS);
        data.tabs = { tab };
        data.activeTab = 1;
        data.cells = nil;
        data.formats = nil;
    end;

    for i = 1, #data.tabs do
        local t = data.tabs[i];
        t.name = t.name or ("Planilha" .. tostring(i));
        t.cells = t.cells or {};
        t.formats = t.formats or {};
        t.colWidths = t.colWidths or {};
        t.merges = t.merges or {};
        t.maxRow = math.max(t.maxRow or 0, SpreadsheetStorage.DEFAULT_ROWS);
        t.maxCol = math.max(t.maxCol or 0, SpreadsheetStorage.DEFAULT_COLS);
    end;

    data.activeTab = math.max(1, math.min(data.activeTab or 1, #data.tabs));
    data.dirtyCells = data.dirtyCells or {};
    data.baseRev = data.baseRev or data.rev or 0;
    return data;
end;

local function writeVHD(uid, data)
    ensureVHDDir();
    local path = getVHDPath(uid);
    local stream = VHD.openFile(path, "w+");
    if stream ~= nil then
        Serializer.valueToStream({
            baseRev = data.baseRev or data.rev or 0,
            rev = data.rev or 0,
            activeTab = data.activeTab or 1,
            theme = data.theme or "dark",
            tabs = data.tabs,
            customRenderRows = data.customRenderRows,
            customRenderCols = data.customRenderCols,
            dirty = data.dirty == true,
            dirtyCells = data.dirtyCells or {},
            dimsDirty = data.dimsDirty == true
        }, stream);
        stream:close();
    end;
end;

local function readVHD(uid)
    local path = getVHDPath(uid);
    if not VHD.fileExists(path) then return nil; end;
    local stream = VHD.openFile(path, "r");
    if stream == nil then return nil; end;

    local ok, data = pcall(function()
        stream.position = 0;
        return Serializer.streamToValue(stream);
    end);
    stream:close();

    if ok and type(data) == "table" then
        return normalizeData(data);
    end;
    return nil;
end;

local function readNDBPayload(sheet)
    if sheet == nil or sheet.payload == nil or sheet.payload == "" then return nil; end;
    local ok, data = pcall(function()
        return Serializer.deserialize(sheet.payload);
    end);
    if ok and type(data) == "table" then
        data = normalizeData(data);
        local rev = tonumber(sheet.rev) or data.rev or 1;
        data.baseRev = rev;
        data.rev = rev;
        data.dirty = false;
        data.dirtyCells = {};
        data.dimsDirty = false;
        return data;
    end;
    return nil;
end;

local function mergeRemoteIntoLocal(localData, ndbData)
    if not localData.dirty then
        return ndbData;
    end;

    local mergedTabs = {};
    for i = 1, math.max(#ndbData.tabs, #localData.tabs) do
        local rTab = ndbData.tabs[i];
        local lTab = localData.tabs[i];
        if rTab ~= nil then
            mergedTabs[i] = {
                name = (lTab and lTab.name) or rTab.name,
                maxRow = math.max(rTab.maxRow or 0, (lTab and lTab.maxRow) or 0),
                maxCol = math.max(rTab.maxCol or 0, (lTab and lTab.maxCol) or 0),
                cells = deepCopy2D(rTab.cells),
                formats = deepCopy2D(rTab.formats),
                colWidths = deepCopy1D(rTab.colWidths),
                merges = deepCopyMerges((lTab and lTab.merges) or rTab.merges)
            };
            if lTab and lTab.colWidths then
                for c, w in pairs(lTab.colWidths) do mergedTabs[i].colWidths[c] = w; end;
            end;
        elseif lTab ~= nil then
            mergedTabs[i] = {
                name = lTab.name,
                maxRow = lTab.maxRow,
                maxCol = lTab.maxCol,
                cells = deepCopy2D(lTab.cells),
                formats = deepCopy2D(lTab.formats),
                colWidths = deepCopy1D(lTab.colWidths),
                merges = deepCopyMerges(lTab.merges)
            };
        end;
    end;

    local hasPending = false;
    for tIdx, rowsMap in pairs(localData.dirtyCells or {}) do
        local mTab = mergedTabs[tIdx];
        local lTab = localData.tabs[tIdx];
        if mTab ~= nil and lTab ~= nil and type(rowsMap) == "table" then
            for r, cols in pairs(rowsMap) do
                if type(cols) == "table" then
                    for c, _ in pairs(cols) do
                        hasPending = true;
                        local localVal = lTab.cells[r] and lTab.cells[r][c] or nil;
                        if localVal == nil or localVal == "" then
                            if mTab.cells[r] ~= nil then
                                mTab.cells[r][c] = nil;
                                if next(mTab.cells[r]) == nil then mTab.cells[r] = nil; end;
                            end;
                        else
                            if mTab.cells[r] == nil then mTab.cells[r] = {}; end;
                            mTab.cells[r][c] = localVal;
                        end;

                        local localFmt = lTab.formats[r] and lTab.formats[r][c] or nil;
                        if localFmt == nil then
                            if mTab.formats[r] ~= nil then
                                mTab.formats[r][c] = nil;
                                if next(mTab.formats[r]) == nil then mTab.formats[r] = nil; end;
                            end;
                        else
                            if mTab.formats[r] == nil then mTab.formats[r] = {}; end;
                            mTab.formats[r][c] = localFmt;
                        end;
                    end;
                end;
            end;
        end;
    end;

    return {
        baseRev = ndbData.rev,
        rev = ndbData.rev,
        activeTab = localData.activeTab or 1,
        theme = localData.theme or ndbData.theme or "dark",
        tabs = mergedTabs,
        customRenderRows = localData.customRenderRows,
        customRenderCols = localData.customRenderCols,
        dirty = hasPending or localData.dimsDirty == true,
        dirtyCells = localData.dirtyCells or {},
        dimsDirty = localData.dimsDirty == true
    };
end;

function SpreadsheetStorage.load(sheet, forceFromNDB)
    if sheet == nil then return newEmptyData(); end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local ndbRev = tonumber(sheet.rev) or 0;

    local localData = memCache[uid] or readVHD(uid);
    local data;

    if localData ~= nil and (localData.baseRev or 0) >= ndbRev and not forceFromNDB then
        data = localData;
    else
        local ndbData = readNDBPayload(sheet);
        if ndbData ~= nil then
            if localData ~= nil and localData.dirty then
                data = mergeRemoteIntoLocal(localData, ndbData);
            else
                data = ndbData;
            end;
            writeVHD(uid, data);
        elseif localData ~= nil then
            data = localData;
        else
            data = newEmptyData();
            writeVHD(uid, data);
        end;
    end;

    memCache[uid] = data;
    return data;
end;

function SpreadsheetStorage.getState(sheet)
    if sheet == nil then return newEmptyData(); end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    if memCache[uid] == nil then
        return SpreadsheetStorage.load(sheet, false);
    end;
    return memCache[uid];
end;

local function resolveTab(data, tabRef)
    if tabRef == nil then
        return data.tabs[data.activeTab or 1], (data.activeTab or 1);
    elseif type(tabRef) == "number" then
        return data.tabs[tabRef], tabRef;
    elseif type(tabRef) == "string" then
        local targetLower = tabRef:lower();
        for i = 1, #data.tabs do
            if (data.tabs[i].name or ""):lower() == targetLower then
                return data.tabs[i], i;
            end;
        end;
    end;
    return nil, nil;
end;

-- Undo / Redo por aba ativa
local function snapshotTab(tab, tIdx)
    return {
        tabIdx = tIdx,
        maxRow = tab.maxRow,
        maxCol = tab.maxCol,
        cells = deepCopy2D(tab.cells),
        formats = deepCopy2D(tab.formats),
        colWidths = deepCopy1D(tab.colWidths),
        merges = deepCopyMerges(tab.merges)
    };
end;

local function applyTabSnapshot(tab, snap)
    tab.maxRow = snap.maxRow;
    tab.maxCol = snap.maxCol;
    tab.cells = deepCopy2D(snap.cells);
    tab.formats = deepCopy2D(snap.formats);
    tab.colWidths = deepCopy1D(snap.colWidths);
    tab.merges = deepCopyMerges(snap.merges);
end;

function SpreadsheetStorage.pushUndo(sheet)
    if sheet == nil then return; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return; end;

    undoStacks[uid] = undoStacks[uid] or {};
    redoStacks[uid] = {};
    table.insert(undoStacks[uid], snapshotTab(tab, tIdx));
    if #undoStacks[uid] > SpreadsheetStorage.MAX_UNDO then
        table.remove(undoStacks[uid], 1);
    end;
end;

function SpreadsheetStorage.undo(sheet, sourceTag)
    if sheet == nil then return false; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local stack = undoStacks[uid];
    if stack == nil or #stack == 0 then return false; end;

    local snap = table.remove(stack);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = data.tabs[snap.tabIdx];
    if tab == nil then return false; end;

    redoStacks[uid] = redoStacks[uid] or {};
    table.insert(redoStacks[uid], snapshotTab(tab, snap.tabIdx));

    applyTabSnapshot(tab, snap);
    data.activeTab = snap.tabIdx;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
    return true;
end;

function SpreadsheetStorage.redo(sheet, sourceTag)
    if sheet == nil then return false; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local stack = redoStacks[uid];
    if stack == nil or #stack == 0 then return false; end;

    local snap = table.remove(stack);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = data.tabs[snap.tabIdx];
    if tab == nil then return false; end;

    undoStacks[uid] = undoStacks[uid] or {};
    table.insert(undoStacks[uid], snapshotTab(tab, snap.tabIdx));

    applyTabSnapshot(tab, snap);
    data.activeTab = snap.tabIdx;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
    return true;
end;

function SpreadsheetStorage.getTheme(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    if data.theme ~= nil then return data.theme; end;
    -- Fallback em preferencia global do VHD
    local prefPath = SpreadsheetStorage.CACHE_DIR .. "/theme.txt";
    if VHD.fileExists(prefPath) then
        local st = VHD.openFile(prefPath, "r");
        if st ~= nil then
            local t = st:readBinary("utf8");
            st:close();
            if t == "light" or t == "dark" then
                data.theme = t;
                return t;
            end;
        end;
    end;
    return "dark";
end;

function SpreadsheetStorage.setTheme(sheet, themeName, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local t = (themeName == "light") and "light" or "dark";
    data.theme = t;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);

    -- Salva preferencia global no VHD para reter mesmo ao fechar imediatamente
    ensureVHDDir();
    local st = VHD.openFile(SpreadsheetStorage.CACHE_DIR .. "/theme.txt", "w+");
    if st ~= nil then
        st:writeBinary("utf8", t);
        st:close();
    end;

    notifyListeners(uid, sourceTag);
end;

-- Configuracao de renderizacao personalizada
function SpreadsheetStorage.getRenderPrefs(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    return data.customRenderRows, data.customRenderCols;
end;

function SpreadsheetStorage.setRenderPrefs(sheet, rows, cols)
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    data.customRenderRows = rows;
    data.customRenderCols = cols;
    writeVHD(uid, data);
end;

-- API de Abas
function SpreadsheetStorage.getTabs(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    return data.tabs, data.activeTab or 1;
end;

function SpreadsheetStorage.setActiveTab(sheet, idx, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    if idx >= 1 and idx <= #data.tabs then
        data.activeTab = idx;
        notifyListeners(SpreadsheetStorage.getSheetUID(sheet), sourceTag);
    end;
end;

function SpreadsheetStorage.addTab(sheet, name, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local tabName = name or ("Planilha" .. tostring(#data.tabs + 1));
    table.insert(data.tabs, newEmptyTab(tabName));
    data.activeTab = #data.tabs;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
    return data.activeTab;
end;

function SpreadsheetStorage.renameActiveTab(sheet, newName, sourceTag)
    if type(newName) ~= "string" or newName == "" then return; end;
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local tab = resolveTab(data);
    if tab ~= nil then
        tab.name = newName;
        data.dimsDirty = true;
        data.dirty = true;
        writeVHD(uid, data);
        notifyListeners(uid, sourceTag);
    end;
end;

function SpreadsheetStorage.deleteActiveTab(sheet, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    if #data.tabs <= 1 then return false; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local idx = data.activeTab or 1;
    table.remove(data.tabs, idx);
    data.activeTab = math.max(1, math.min(idx, #data.tabs));
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
    return true;
end;

function SpreadsheetStorage.getDimensions(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return SpreadsheetStorage.DEFAULT_ROWS, SpreadsheetStorage.DEFAULT_COLS; end;
    return tab.maxRow or SpreadsheetStorage.DEFAULT_ROWS, tab.maxCol or SpreadsheetStorage.DEFAULT_COLS;
end;

function SpreadsheetStorage.setDimensions(sheet, maxRow, maxCol, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;
    if maxRow then tab.maxRow = math.max(1, maxRow); end;
    if maxCol then tab.maxCol = math.max(1, maxCol); end;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.getColWidth(sheet, c)
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil or tab.colWidths == nil then return SpreadsheetStorage.DEFAULT_COL_WIDTH; end;
    return tonumber(tab.colWidths[c]) or SpreadsheetStorage.DEFAULT_COL_WIDTH;
end;

function SpreadsheetStorage.setColWidth(sheet, c, width, sourceTag)
    local data = SpreadsheetStorage.getState(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;
    tab.colWidths = tab.colWidths or {};
    tab.colWidths[c] = math.max(40, math.min(420, math.floor(width)));
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.getCell(sheet, r, c, tabRef)
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data, tabRef);
    if tab == nil or tab.cells == nil then return ""; end;
    local row = tab.cells[r];
    if row == nil then return ""; end;
    local v = row[c];
    if v == nil then return ""; end;
    return tostring(v);
end;

function SpreadsheetStorage.setCell(sheet, r, c, value, sourceTag, skipUndo)
    if sheet == nil then return; end;
    if not skipUndo then SpreadsheetStorage.pushUndo(sheet); end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return; end;

    if value == nil or value == "" then
        if tab.cells[r] ~= nil then
            tab.cells[r][c] = nil;
            if next(tab.cells[r]) == nil then tab.cells[r] = nil; end;
        end;
    else
        if tab.cells[r] == nil then tab.cells[r] = {}; end;
        tab.cells[r][c] = tostring(value);
        if r > (tab.maxRow or 0) then tab.maxRow = r; data.dimsDirty = true; end;
        if c > (tab.maxCol or 0) then tab.maxCol = c; data.dimsDirty = true; end;
    end;

    data.dirtyCells[tIdx] = data.dirtyCells[tIdx] or {};
    data.dirtyCells[tIdx][r] = data.dirtyCells[tIdx][r] or {};
    data.dirtyCells[tIdx][r][c] = true;
    data.dirty = true;

    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.clearRange(sheet, r1, c1, r2, c2, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return; end;

    data.dirtyCells[tIdx] = data.dirtyCells[tIdx] or {};
    for r = r1, r2 do
        if tab.cells[r] ~= nil then
            for c = c1, c2 do
                tab.cells[r][c] = nil;
                data.dirtyCells[tIdx][r] = data.dirtyCells[tIdx][r] or {};
                data.dirtyCells[tIdx][r][c] = true;
            end;
            if next(tab.cells[r]) == nil then tab.cells[r] = nil; end;
        end;
    end;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.getCellFormat(sheet, r, c)
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil or tab.formats == nil or tab.formats[r] == nil then return nil; end;
    return tab.formats[r][c];
end;

function SpreadsheetStorage.setFormatRange(sheet, r1, c1, r2, c2, mutatorFn, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return; end;

    tab.formats = tab.formats or {};
    data.dirtyCells[tIdx] = data.dirtyCells[tIdx] or {};

    for r = r1, r2 do
        for c = c1, c2 do
            local cur = (tab.formats[r] and tab.formats[r][c]) or {};
            local nextFmt = mutatorFn(cur, r, c);
            local isEmpty = (nextFmt == nil) or (not nextFmt.bold and nextFmt.bg == nil and nextFmt.fg == nil and nextFmt.align == nil);
            if isEmpty then
                if tab.formats[r] ~= nil then
                    tab.formats[r][c] = nil;
                    if next(tab.formats[r]) == nil then tab.formats[r] = nil; end;
                end;
            else
                tab.formats[r] = tab.formats[r] or {};
                tab.formats[r][c] = {
                    bold = nextFmt.bold == true or nil,
                    bg = nextFmt.bg,
                    fg = nextFmt.fg,
                    align = nextFmt.align
                };
            end;
            data.dirtyCells[tIdx][r] = data.dirtyCells[tIdx][r] or {};
            data.dirtyCells[tIdx][r][c] = true;
        end;
    end;

    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

-- Mesclagem de Celulas
function SpreadsheetStorage.getMerges(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    return (tab and tab.merges) or {};
end;

function SpreadsheetStorage.getMergeAt(sheet, r, c)
    local merges = SpreadsheetStorage.getMerges(sheet);
    for i = 1, #merges do
        local m = merges[i];
        if r >= m.r1 and r <= m.r2 and c >= m.c1 and c <= m.c2 then
            return m, i;
        end;
    end;
    return nil, nil;
end;

function SpreadsheetStorage.toggleMergeRange(sheet, r1, c1, r2, c2, sourceTag)
    if sheet == nil then return false; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return false; end;
    tab.merges = tab.merges or {};

    -- Se ja houver merge tocando esse intervalo, remove (desmescla)
    local removed = false;
    for i = #tab.merges, 1, -1 do
        local m = tab.merges[i];
        if not (m.r2 < r1 or m.r1 > r2 or m.c2 < c1 or m.c1 > c2) then
            table.remove(tab.merges, i);
            removed = true;
        end;
    end;

    if not removed and (r2 > r1 or c2 > c1) then
        table.insert(tab.merges, { r1 = r1, c1 = c1, r2 = r2, c2 = c2 });
    end;

    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
    return not removed;
end;

-- Preenchimento relativo (Ctrl+D / Ctrl+R) com ajuste de referencias nao-absolutas ($)
local function shiftFormulaRefs(formulaStr, dRow, dCol)
    if type(formulaStr) ~= "string" or formulaStr:sub(1, 1) ~= "=" then
        return formulaStr;
    end;
    return (formulaStr:gsub("(%$?)([A-Za-z]+)(%$?)(%d+)", function(absC, colStr, absR, rowStr)
        local c = SpreadsheetFormula.colNameToIndex(colStr);
        local r = tonumber(rowStr);
        if not c or not r then return absC .. colStr .. absR .. rowStr; end;
        if absC == "" then c = math.max(1, c + dCol); end;
        if absR == "" then r = math.max(1, r + dRow); end;
        return absC .. SpreadsheetFormula.colIndexToName(c) .. absR .. tostring(r);
    end));
end;

function SpreadsheetStorage.fillDown(sheet, r1, c1, r2, c2, sourceTag)
    if sheet == nil or r2 <= r1 then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    for c = c1, c2 do
        local src = SpreadsheetStorage.getCell(sheet, r1, c);
        for r = r1 + 1, r2 do
            local val = shiftFormulaRefs(src, r - r1, 0);
            SpreadsheetStorage.setCell(sheet, r, c, val, sourceTag, true);
        end;
    end;
end;

function SpreadsheetStorage.fillRight(sheet, r1, c1, r2, c2, sourceTag)
    if sheet == nil or c2 <= c1 then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    for r = r1, r2 do
        local src = SpreadsheetStorage.getCell(sheet, r, c1);
        for c = c1 + 1, c2 do
            local val = shiftFormulaRefs(src, 0, c - c1);
            SpreadsheetStorage.setCell(sheet, r, c, val, sourceTag, true);
        end;
    end;
end;

-- Inserir / Excluir Linha e Coluna
function SpreadsheetStorage.insertRow(sheet, atRow, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;

    local newCells, newFormats = {}, {};
    for r, row in pairs(tab.cells) do
        newCells[r >= atRow and (r + 1) or r] = row;
    end;
    for r, row in pairs(tab.formats) do
        newFormats[r >= atRow and (r + 1) or r] = row;
    end;
    tab.cells = newCells;
    tab.formats = newFormats;
    tab.maxRow = (tab.maxRow or SpreadsheetStorage.DEFAULT_ROWS) + 1;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.deleteRow(sheet, atRow, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;

    local newCells, newFormats = {}, {};
    for r, row in pairs(tab.cells) do
        if r < atRow then newCells[r] = row;
        elseif r > atRow then newCells[r - 1] = row; end;
    end;
    for r, row in pairs(tab.formats) do
        if r < atRow then newFormats[r] = row;
        elseif r > atRow then newFormats[r - 1] = row; end;
    end;
    tab.cells = newCells;
    tab.formats = newFormats;
    tab.maxRow = math.max(SpreadsheetStorage.DEFAULT_ROWS, (tab.maxRow or 1) - 1);
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.insertCol(sheet, atCol, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;

    for _, tbl in ipairs({ tab.cells, tab.formats }) do
        for r, row in pairs(tbl) do
            local newRow = {};
            for c, v in pairs(row) do
                newRow[c >= atCol and (c + 1) or c] = v;
            end;
            tbl[r] = newRow;
        end;
    end;
    tab.maxCol = (tab.maxCol or SpreadsheetStorage.DEFAULT_COLS) + 1;
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.deleteCol(sheet, atCol, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;

    for _, tbl in ipairs({ tab.cells, tab.formats }) do
        for r, row in pairs(tbl) do
            local newRow = {};
            for c, v in pairs(row) do
                if c < atCol then newRow[c] = v;
                elseif c > atCol then newRow[c - 1] = v; end;
            end;
            tbl[r] = next(newRow) and newRow or nil;
        end;
    end;
    tab.maxCol = math.max(SpreadsheetStorage.DEFAULT_COLS, (tab.maxCol or 1) - 1);
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

-- Ordenar intervalo por uma coluna
function SpreadsheetStorage.sortRangeByCol(sheet, r1, c1, r2, c2, sortCol, ascending, sourceTag)
    if sheet == nil or r2 <= r1 then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab = resolveTab(data);
    if tab == nil then return; end;

    local rows = {};
    for r = r1, r2 do
        local rowCells, rowFmts = {}, {};
        for c = c1, c2 do
            rowCells[c] = tab.cells[r] and tab.cells[r][c] or nil;
            rowFmts[c] = tab.formats[r] and tab.formats[r][c] or nil;
        end;
        table.insert(rows, { key = rowCells[sortCol] or "", cells = rowCells, fmts = rowFmts });
    end;

    table.sort(rows, function(a, b)
        local na = tonumber((tostring(a.key):gsub(",", ".")));
        local nb = tonumber((tostring(b.key):gsub(",", ".")));
        if na and nb then
            if ascending then return na < nb; else return na > nb; end;
        end;
        local sa, sb = tostring(a.key):lower(), tostring(b.key):lower();
        if ascending then return sa < sb; else return sa > sb; end;
    end);

    for i = 1, #rows do
        local r = r1 + i - 1;
        for c = c1, c2 do
            if rows[i].cells[c] ~= nil then
                tab.cells[r] = tab.cells[r] or {};
                tab.cells[r][c] = rows[i].cells[c];
            elseif tab.cells[r] ~= nil then
                tab.cells[r][c] = nil;
            end;
            if rows[i].fmts[c] ~= nil then
                tab.formats[r] = tab.formats[r] or {};
                tab.formats[r][c] = rows[i].fmts[c];
            elseif tab.formats[r] ~= nil then
                tab.formats[r][c] = nil;
            end;
        end;
    end;

    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.importMatrix(sheet, matrix, maxCols, clearExisting, syncNow, sourceTag, startRow, startCol)
    if sheet == nil then return 0, 0; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return 0, 0; end;

    startRow = startRow or 1;
    startCol = startCol or 1;
    data.dirtyCells[tIdx] = data.dirtyCells[tIdx] or {};

    if clearExisting then
        for r, row in pairs(tab.cells) do
            if type(row) == "table" then
                for c, _ in pairs(row) do
                    data.dirtyCells[tIdx][r] = data.dirtyCells[tIdx][r] or {};
                    data.dirtyCells[tIdx][r][c] = true;
                end;
            end;
        end;
        tab.cells = {};
        tab.formats = {};
        tab.merges = {};
    end;

    local numRows = startRow + #matrix - 1;
    local numCols = startCol + (maxCols or 0) - 1;
    tab.maxRow = math.max(tab.maxRow or 0, numRows, SpreadsheetStorage.DEFAULT_ROWS);
    tab.maxCol = math.max(tab.maxCol or 0, numCols, SpreadsheetStorage.DEFAULT_COLS);
    data.dimsDirty = true;

    for r = 1, #matrix do
        local row = matrix[r];
        local tr = startRow + r - 1;
        for c = 1, #row do
            local tc = startCol + c - 1;
            local val = row[c];
            if val ~= nil and val ~= "" then
                if tab.cells[tr] == nil then tab.cells[tr] = {}; end;
                tab.cells[tr][tc] = tostring(val);
                data.dirtyCells[tIdx][tr] = data.dirtyCells[tIdx][tr] or {};
                data.dirtyCells[tIdx][tr][tc] = true;
            end;
        end;
    end;

    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);

    if syncNow then
        SpreadsheetStorage.syncToNDB(sheet, true);
    end;

    return #matrix, maxCols or 0;
end;

function SpreadsheetStorage.importTabs(sheet, parsedTabs, syncNow, sourceTag)
    if sheet == nil or type(parsedTabs) ~= "table" or #parsedTabs == 0 then return 0; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);

    data.tabs = {};
    for i = 1, #parsedTabs do
        local pt = parsedTabs[i];
        table.insert(data.tabs, {
            name = pt.name or ("Planilha" .. tostring(i)),
            maxRow = math.max(pt.maxRow or 0, SpreadsheetStorage.DEFAULT_ROWS),
            maxCol = math.max(pt.maxCol or 0, SpreadsheetStorage.DEFAULT_COLS),
            cells = pt.cells or {},
            formats = {},
            colWidths = {},
            merges = {}
        });
    end;
    data.activeTab = 1;
    data.dirtyCells = {};
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    notifyListeners(uid, sourceTag);

    if syncNow then
        SpreadsheetStorage.syncToNDB(sheet, true);
    end;
    return #data.tabs;
end;

function SpreadsheetStorage.clearActiveTab(sheet, sourceTag)
    if sheet == nil then return; end;
    SpreadsheetStorage.pushUndo(sheet);
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);
    local tab, tIdx = resolveTab(data);
    if tab == nil then return; end;

    data.baseRev = tonumber(sheet.rev) or data.baseRev or 0;
    tab.cells = {};
    tab.formats = {};
    tab.merges = {};
    tab.maxRow = SpreadsheetStorage.DEFAULT_ROWS;
    tab.maxCol = SpreadsheetStorage.DEFAULT_COLS;
    data.dirtyCells[tIdx] = {};
    data.dimsDirty = true;
    data.dirty = true;
    writeVHD(uid, data);
    SpreadsheetStorage.syncToNDB(sheet, true);
    notifyListeners(uid, sourceTag);
end;

function SpreadsheetStorage.syncToNDB(sheet, force)
    if sheet == nil then return false; end;
    local uid = SpreadsheetStorage.getSheetUID(sheet);
    local data = SpreadsheetStorage.getState(sheet);

    if not force and not data.dirty then
        return false;
    end;

    local remoteRev = tonumber(sheet.rev) or 0;
    if remoteRev > (data.baseRev or 0) then
        local ndbData = readNDBPayload(sheet);
        if ndbData ~= nil then
            data = mergeRemoteIntoLocal(data, ndbData);
            memCache[uid] = data;
        end;
    end;

    local nextRev = math.max(remoteRev, (data.rev or 0)) + 1;
    local packed = Serializer.serialize({
        rev = nextRev,
        activeTab = data.activeTab or 1,
        theme = data.theme or "dark",
        tabs = data.tabs
    });

    local tr = NDB.newTransaction(sheet);
    NDB.pushTransaction(sheet, tr);
    NDB.beginUpdate(sheet);

    local ok, err = pcall(function()
        sheet.rev = nextRev;
        sheet.payload = packed;
    end);

    NDB.endUpdate(sheet);
    NDB.popTransaction(sheet);

    if ok then
        tr:commit();
        data.baseRev = nextRev;
        data.rev = nextRev;
        data.dirty = false;
        data.dirtyCells = {};
        data.dimsDirty = false;
        writeVHD(uid, data);
        return true;
    else
        tr:rollback();
        error(err);
    end;
end;

function SpreadsheetStorage.isDirty(sheet)
    local data = SpreadsheetStorage.getState(sheet);
    return data.dirty == true;
end;

return SpreadsheetStorage;
