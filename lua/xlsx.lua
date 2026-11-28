-- Leitor e Gerador de .xlsx (OpenXML + ZIP + Raw DEFLATE RFC 1951) em Lua 5.3+ puro
local SLAXML = require("slaxdom.dlua");

SpreadsheetXLSX = {};

-- =========================================================
-- 1. CRC-32 (para gerar entradas ZIP validas)
-- =========================================================
local CRC_TABLE = {};
for i = 0, 255 do
    local c = i;
    for _ = 1, 8 do
        if (c & 1) ~= 0 then
            c = 0xEDB88320 ~ (c >> 1);
        else
            c = c >> 1;
        end;
    end;
    CRC_TABLE[i] = c;
end;

local function crc32(str)
    local crc = 0xFFFFFFFF;
    for i = 1, #str do
        local b = str:byte(i);
        crc = CRC_TABLE[(crc ~ b) & 0xFF] ~ (crc >> 8);
    end;
    return crc ~ 0xFFFFFFFF;
end;

-- =========================================================
-- 2. Raw DEFLATE (RFC 1951) Decompressor em Lua 5.3+ puro
-- =========================================================
local LENGTH_BASE = {
    3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,
    35,43,51,59,67,83,99,115,131,163,195,227,258
};
local LENGTH_EXTRA = {
    0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,
    3,3,3,3,4,4,4,4,5,5,5,5,0
};
local DIST_BASE = {
    1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,
    257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577
};
local DIST_EXTRA = {
    0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,
    7,7,8,8,9,9,10,10,11,11,12,12,13,13
};
local CL_ORDER = { 17, 18, 19, 1, 9, 8, 10, 7, 11, 6, 12, 5, 13, 4, 14, 3, 15, 2, 16 };

local function buildHuffman(lengths, numSyms)
    local blCount = {};
    local maxBits = 0;
    for i = 1, numSyms do
        local l = lengths[i] or 0;
        if l > 0 then
            blCount[l] = (blCount[l] or 0) + 1;
            if l > maxBits then maxBits = l; end;
        end;
    end;
    if maxBits == 0 then return { maxBits = 0, codes = {} }; end;

    local nextCode = {};
    local code = 0;
    for bits = 1, maxBits do
        code = (code + (blCount[bits - 1] or 0)) << 1;
        nextCode[bits] = code;
    end;

    local tableByLen = {};
    for bits = 1, maxBits do tableByLen[bits] = {}; end;

    for sym = 0, numSyms - 1 do
        local len = lengths[sym + 1] or 0;
        if len > 0 then
            local c = nextCode[len];
            nextCode[len] = c + 1;
            tableByLen[len][c] = sym;
        end;
    end;

    return { maxBits = maxBits, byLen = tableByLen };
end;

local FIXED_LIT_TREE, FIXED_DIST_TREE;
do
    local litLens = {};
    for i = 1, 144 do litLens[i] = 8; end;
    for i = 145, 256 do litLens[i] = 9; end;
    for i = 257, 280 do litLens[i] = 7; end;
    for i = 281, 288 do litLens[i] = 8; end;
    FIXED_LIT_TREE = buildHuffman(litLens, 288);

    local distLens = {};
    for i = 1, 32 do distLens[i] = 5; end;
    FIXED_DIST_TREE = buildHuffman(distLens, 32);
end;

local function inflateRaw(data)
    local pos = 1;
    local len = #data;
    local bitBuf = 0;
    local bitCnt = 0;

    local function readBits(n)
        while bitCnt < n do
            if pos > len then error("EOF inesperado no stream DEFLATE"); end;
            bitBuf = bitBuf | (data:byte(pos) << bitCnt);
            pos = pos + 1;
            bitCnt = bitCnt + 8;
        end;
        local val = bitBuf & ((1 << n) - 1);
        bitBuf = bitBuf >> n;
        bitCnt = bitCnt - n;
        return val;
    end;

    local function alignByte()
        bitBuf = 0;
        bitCnt = 0;
    end;

    local function decodeSym(tree)
        local code = 0;
        for bits = 1, tree.maxBits do
            code = (code << 1) | readBits(1);
            local sym = tree.byLen[bits][code];
            if sym ~= nil then return sym; end;
        end;
        error("Codigo Huffman invalido no DEFLATE");
    end;

    local out = {};
    local outLen = 0;
    local bfinal = 0;

    while bfinal == 0 do
        bfinal = readBits(1);
        local btype = readBits(2);

        if btype == 0 then
            alignByte();
            if pos + 3 > len then error("Bloco uncompressed truncado"); end;
            local bLen = data:byte(pos) | (data:byte(pos + 1) << 8);
            pos = pos + 4; -- pula bLen + nLen
            if bLen > 0 then
                local chunk = data:sub(pos, pos + bLen - 1);
                for i = 1, #chunk do
                    outLen = outLen + 1;
                    out[outLen] = chunk:sub(i, i);
                end;
                pos = pos + bLen;
            end;
        elseif btype == 1 or btype == 2 then
            local litTree, distTree;
            if btype == 1 then
                litTree = FIXED_LIT_TREE;
                distTree = FIXED_DIST_TREE;
            else
                local hlit = readBits(5) + 257;
                local hdist = readBits(5) + 1;
                local hclen = readBits(4) + 4;

                local clLens = {};
                for i = 1, 19 do clLens[i] = 0; end;
                for i = 1, hclen do
                    clLens[CL_ORDER[i]] = readBits(3);
                end;
                local clTree = buildHuffman(clLens, 19);

                local allLens = {};
                local idx = 1;
                local total = hlit + hdist;
                while idx <= total do
                    local sym = decodeSym(clTree);
                    if sym < 16 then
                        allLens[idx] = sym;
                        idx = idx + 1;
                    else
                        local rep, val = 0, 0;
                        if sym == 16 then
                            val = allLens[idx - 1] or 0;
                            rep = readBits(2) + 3;
                        elseif sym == 17 then
                            val = 0;
                            rep = readBits(3) + 3;
                        else
                            val = 0;
                            rep = readBits(7) + 11;
                        end;
                        for _ = 1, rep do
                            allLens[idx] = val;
                            idx = idx + 1;
                        end;
                    end;
                end;

                local litLens, distLens = {}, {};
                for i = 1, hlit do litLens[i] = allLens[i]; end;
                for i = 1, hdist do distLens[i] = allLens[hlit + i]; end;
                litTree = buildHuffman(litLens, hlit);
                distTree = buildHuffman(distLens, hdist);
            end;

            while true do
                local sym = decodeSym(litTree);
                if sym < 256 then
                    outLen = outLen + 1;
                    out[outLen] = string.char(sym);
                elseif sym == 256 then
                    break;
                else
                    local lIdx = sym - 256;
                    local copyLen = LENGTH_BASE[lIdx] + readBits(LENGTH_EXTRA[lIdx]);
                    local dSym = decodeSym(distTree) + 1;
                    local dist = DIST_BASE[dSym] + readBits(DIST_EXTRA[dSym]);
                    for _ = 1, copyLen do
                        outLen = outLen + 1;
                        out[outLen] = out[outLen - dist] or "\0";
                    end;
                end;
            end;
        else
            error("Tipo de bloco DEFLATE invalido");
        end;
    end;

    return table.concat(out);
end;

-- =========================================================
-- 3. ZIP Reader (via Central Directory para suportar Data Descriptors) & Writer
-- =========================================================
local function u16(s, i) return s:byte(i) | (s:byte(i + 1) << 8); end;
local function u32(s, i)
    return s:byte(i) | (s:byte(i + 1) << 8) | (s:byte(i + 2) << 16) | (s:byte(i + 3) << 24);
end;
local function p16(v) return string.pack("<I2", v); end;
local function p32(v) return string.pack("<I4", v & 0xFFFFFFFF); end;

local function zipReadFiles(zipData)
    -- Procura End of Central Directory (PK\x05\x06) de tras para frente
    local eocdPos = nil;
    local minSearch = math.max(1, #zipData - 65560);
    for i = #zipData - 21, minSearch, -1 do
        if zipData:byte(i) == 0x50 and zipData:byte(i + 1) == 0x4B
           and zipData:byte(i + 2) == 0x05 and zipData:byte(i + 3) == 0x06 then
            eocdPos = i;
            break;
        end;
    end;
    if not eocdPos then error("Arquivo .xlsx invalido (nao e um ZIP valido)."); end;

    local totalEntries = u16(zipData, eocdPos + 10);
    local cdOffset = u32(zipData, eocdPos + 16) + 1; -- 1-based

    local files = {};
    local p = cdOffset;
    for _ = 1, totalEntries do
        if u32(zipData, p) ~= 0x02014B50 then break; end;
        local method = u16(zipData, p + 10);
        local compSize = u32(zipData, p + 20);
        local nameLen = u16(zipData, p + 28);
        local extraLen = u16(zipData, p + 30);
        local commentLen = u16(zipData, p + 32);
        local localHeaderOff = u32(zipData, p + 42) + 1;
        local name = zipData:sub(p + 46, p + 46 + nameLen - 1);
        p = p + 46 + nameLen + extraLen + commentLen;

        if u32(zipData, localHeaderOff) == 0x04034B50 then
            local lNameLen = u16(zipData, localHeaderOff + 26);
            local lExtraLen = u16(zipData, localHeaderOff + 28);
            local dataStart = localHeaderOff + 30 + lNameLen + lExtraLen;
            local rawChunk = zipData:sub(dataStart, dataStart + compSize - 1);

            if method == 0 then
                files[name] = rawChunk;
            elseif method == 8 then
                files[name] = inflateRaw(rawChunk);
            end;
        end;
    end;

    return files;
end;

local function zipWriteFiles(entries)
    local bodyParts = {};
    local cdParts = {};
    local offset = 0;

    for _, entry in ipairs(entries) do
        local name = entry.name;
        local data = entry.data;
        local crc = crc32(data);
        local size = #data;

        local localHdr = "PK\3\4"
            .. p16(20) -- version needed
            .. p16(0)  -- flags (UTF-8 opcional)
            .. p16(0)  -- method STORE (0)
            .. p16(0) .. p16(0x5421) -- mod time/date
            .. p32(crc)
            .. p32(size)
            .. p32(size)
            .. p16(#name)
            .. p16(0)
            .. name;

        table.insert(bodyParts, localHdr);
        table.insert(bodyParts, data);

        local cdHdr = "PK\1\2"
            .. p16(20) .. p16(20)
            .. p16(0) .. p16(0)
            .. p16(0) .. p16(0x5421)
            .. p32(crc)
            .. p32(size)
            .. p32(size)
            .. p16(#name)
            .. p16(0) .. p16(0) .. p16(0) .. p16(0)
            .. p32(0)
            .. p32(offset)
            .. name;

        table.insert(cdParts, cdHdr);
        offset = offset + #localHdr + size;
    end;

    local cdData = table.concat(cdParts);
    local eocd = "PK\5\6"
        .. p16(0) .. p16(0)
        .. p16(#entries) .. p16(#entries)
        .. p32(#cdData)
        .. p32(offset)
        .. p16(0);

    return table.concat(bodyParts) .. cdData .. eocd;
end;

-- =========================================================
-- 4. OpenXML (.xlsx) Parser & Serializer
-- =========================================================
local function xmlEscape(s)
    if s == nil then return ""; end;
    return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&apos;"));
end;

local function getTextContent(el)
    if el == nil or el.kids == nil then return ""; end;
    local parts = {};
    for _, k in ipairs(el.kids) do
        if k.type == "text" and k.value ~= nil then
            table.insert(parts, k.value);
        elseif k.type == "element" then
            table.insert(parts, getTextContent(k));
        end;
    end;
    return table.concat(parts);
end;

local function parseSharedStrings(xmlText)
    local list = {};
    if not xmlText or xmlText == "" then return list; end;
    local ok, doc = pcall(function() return SLAXML:dom(xmlText); end);
    if not ok or not doc or not doc.root then return list; end;

    for _, si in ipairs(doc.root.el or {}) do
        if si.name == "si" then
            table.insert(list, getTextContent(si));
        end;
    end;
    return list;
end;

local function parseWorksheetXML(xmlText, sharedStrings)
    local cells = {};
    local maxRow, maxCol = 0, 0;
    local ok, doc = pcall(function() return SLAXML:dom(xmlText); end);
    if not ok or not doc or not doc.root then return cells, 1, 1; end;

    local sheetData = nil;
    for _, el in ipairs(doc.root.el or {}) do
        if el.name == "sheetData" then sheetData = el; break; end;
    end;
    if not sheetData then return cells, 1, 1; end;

    local curRow = 0;
    for _, rowEl in ipairs(sheetData.el or {}) do
        if rowEl.name == "row" then
            curRow = tonumber(rowEl.attr and rowEl.attr.r) or (curRow + 1);
            local curCol = 0;
            for _, cEl in ipairs(rowEl.el or {}) do
                if cEl.name == "c" then
                    local ref = cEl.attr and cEl.attr.r;
                    local r, c;
                    if ref then
                        r, c = SpreadsheetFormula.parseCellRef(ref);
                    end;
                    r = r or curRow;
                    c = c or (curCol + 1);
                    curCol = c;
                    if r > maxRow then maxRow = r; end;
                    if c > maxCol then maxCol = c; end;

                    local cellType = cEl.attr and cEl.attr.t;
                    local fText, vText, isText = nil, nil, nil;
                    for _, child in ipairs(cEl.el or {}) do
                        if child.name == "f" then
                            fText = getTextContent(child);
                        elseif child.name == "v" then
                            vText = getTextContent(child);
                        elseif child.name == "is" then
                            isText = getTextContent(child);
                        end;
                    end;

                    local finalVal = nil;
                    if fText ~= nil and fText ~= "" then
                        finalVal = "=" .. fText;
                    elseif cellType == "s" and vText ~= nil then
                        local idx = (tonumber(vText) or 0) + 1;
                        finalVal = sharedStrings[idx] or "";
                    elseif cellType == "inlineStr" and isText ~= nil then
                        finalVal = isText;
                    elseif cellType == "b" and vText ~= nil then
                        finalVal = (vText == "1") and "VERDADEIRO" or "FALSO";
                    elseif vText ~= nil then
                        finalVal = vText;
                    end;

                    if finalVal ~= nil and finalVal ~= "" then
                        cells[r] = cells[r] or {};
                        cells[r][c] = finalVal;
                    end;
                end;
            end;
        end;
    end;

    return cells, math.max(1, maxRow), math.max(1, maxCol);
end;

--- Importa um arquivo .xlsx (bytes binarios) e retorna lista de abas { name, cells, maxRow, maxCol }.
function SpreadsheetXLSX.parse(binaryStr)
    local files = zipReadFiles(binaryStr);
    local sharedStrings = parseSharedStrings(files["xl/sharedStrings.xml"]);

    -- Mapeia rId -> Target em xl/_rels/workbook.xml.rels
    local relTargets = {};
    local relsXml = files["xl/_rels/workbook.xml.rels"];
    if relsXml then
        local ok, doc = pcall(function() return SLAXML:dom(relsXml); end);
        if ok and doc and doc.root then
            for _, rel in ipairs(doc.root.el or {}) do
                if rel.name == "Relationship" and rel.attr then
                    local id = rel.attr.Id;
                    local target = rel.attr.Target;
                    if id and target then
                        if target:sub(1, 1) == "/" then target = target:sub(2);
                        elseif not target:match("^xl/") then target = "xl/" .. target; end;
                        relTargets[id] = target;
                    end;
                end;
            end;
        end;
    end;

    -- Le ordem e nomes das abas em xl/workbook.xml
    local parsedTabs = {};
    local wbXml = files["xl/workbook.xml"];
    if wbXml then
        local ok, doc = pcall(function() return SLAXML:dom(wbXml); end);
        if ok and doc and doc.root then
            for _, el in ipairs(doc.root.el or {}) do
                if el.name == "sheets" then
                    for idx, sh in ipairs(el.el or {}) do
                        if sh.name == "sheet" and sh.attr then
                            local name = sh.attr.name or ("Planilha" .. idx);
                            local rid = sh.attr["id"] or sh.attr["r:id"];
                            local path = (rid and relTargets[rid]) or ("xl/worksheets/sheet" .. idx .. ".xml");
                            local wsXml = files[path];
                            if wsXml then
                                local cells, maxR, maxC = parseWorksheetXML(wsXml, sharedStrings);
                                table.insert(parsedTabs, {
                                    name = name,
                                    cells = cells,
                                    maxRow = maxR,
                                    maxCol = maxC
                                });
                            end;
                        end;
                    end;
                end;
            end;
        end;
    end;

    -- Fallback se nao encontrou workbook.xml
    if #parsedTabs == 0 and files["xl/worksheets/sheet1.xml"] then
        local cells, maxR, maxC = parseWorksheetXML(files["xl/worksheets/sheet1.xml"], sharedStrings);
        table.insert(parsedTabs, { name = "Planilha1", cells = cells, maxRow = maxR, maxCol = maxC });
    end;

    return parsedTabs;
end;

--- Exporta todas as abas para um binario .xlsx valido que abre no Excel / Google Sheets.
function SpreadsheetXLSX.serialize(tabs, getEvalFn)
    local entries = {};

    local ctParts = {
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
        '<Default Extension="xml" ContentType="application/xml"/>',
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
    };

    local wbSheets = {};
    local wbRels = {};

    for tIdx = 1, #tabs do
        local tab = tabs[tIdx];
        local tabName = xmlEscape(tab.name or ("Planilha" .. tIdx));
        table.insert(ctParts, string.format(
            '<Override PartName="/xl/worksheets/sheet%d.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>',
            tIdx
        ));
        table.insert(wbSheets, string.format(
            '<sheet name="%s" sheetId="%d" r:id="rId%d"/>', tabName, tIdx, tIdx
        ));
        table.insert(wbRels, string.format(
            '<Relationship Id="rId%d" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet%d.xml"/>',
            tIdx, tIdx
        ));

        local wsParts = {
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
        };

        local maxR = tab.maxRow or 1;
        local maxC = tab.maxCol or 1;
        for r = 1, maxR do
            local rowCells = tab.cells and tab.cells[r];
            if rowCells ~= nil and next(rowCells) ~= nil then
                table.insert(wsParts, string.format('<row r="%d">', r));
                for c = 1, maxC do
                    local raw = rowCells[c];
                    if raw ~= nil and raw ~= "" then
                        local ref = SpreadsheetFormula.colIndexToName(c) .. tostring(r);
                        local sRaw = tostring(raw);
                        if sRaw:sub(1, 1) == "=" then
                            local evalVal = getEvalFn and getEvalFn(r, c, tab.name) or "";
                            local num = tonumber((tostring(evalVal):gsub(",", ".")));
                            if num ~= nil then
                                table.insert(wsParts, string.format('<c r="%s"><f>%s</f><v>%s</v></c>', ref, xmlEscape(sRaw:sub(2)), tostring(num)));
                            else
                                table.insert(wsParts, string.format('<c r="%s" t="str"><f>%s</f><v>%s</v></c>', ref, xmlEscape(sRaw:sub(2)), xmlEscape(evalVal)));
                            end;
                        else
                            local num = tonumber((sRaw:gsub(",", ".")));
                            if num ~= nil then
                                table.insert(wsParts, string.format('<c r="%s"><v>%s</v></c>', ref, tostring(num)));
                            else
                                table.insert(wsParts, string.format('<c r="%s" t="inlineStr"><is><t>%s</t></is></c>', ref, xmlEscape(sRaw)));
                            end;
                        end;
                    end;
                end;
                table.insert(wsParts, '</row>');
            end;
        end;

        table.insert(wsParts, '</sheetData></worksheet>');
        table.insert(entries, { name = string.format("xl/worksheets/sheet%d.xml", tIdx), data = table.concat(wsParts) });
    end;

    table.insert(ctParts, '</Types>');

    local rootRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        .. '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        .. '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        .. '</Relationships>';

    local workbookXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        .. '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        .. '<sheets>' .. table.concat(wbSheets) .. '</sheets></workbook>';

    local wbRelsXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        .. '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        .. table.concat(wbRels) .. '</Relationships>';

    table.insert(entries, 1, { name = "[Content_Types].xml", data = table.concat(ctParts) });
    table.insert(entries, 2, { name = "_rels/.rels", data = rootRels });
    table.insert(entries, 3, { name = "xl/workbook.xml", data = workbookXml });
    table.insert(entries, 4, { name = "xl/_rels/workbook.xml.rels", data = wbRelsXml });

    return zipWriteFiles(entries);
end;

return SpreadsheetXLSX;
