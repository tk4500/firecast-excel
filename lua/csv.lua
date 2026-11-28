-- Parser e serializador RFC 4180 para CSV e TSV (Copiar/Colar do Excel)
-- Inclui deteccao automatica de delimitador e conversao automatica Windows-1252 -> UTF-8
SpreadsheetCSV = {};

-- Tabela de mapeamento dos bytes 0x80..0x9F do Windows-1252 (CP1252) para Unicode
local CP1252_MAP = {
    [0x80] = 0x20AC, [0x82] = 0x201A, [0x83] = 0x0192, [0x84] = 0x201E,
    [0x85] = 0x2026, [0x86] = 0x2020, [0x87] = 0x2021, [0x88] = 0x02C6,
    [0x89] = 0x2030, [0x8A] = 0x0160, [0x8B] = 0x2039, [0x8C] = 0x0152,
    [0x8E] = 0x017D, [0x91] = 0x2018, [0x92] = 0x2019, [0x93] = 0x201C,
    [0x94] = 0x201D, [0x95] = 0x2022, [0x96] = 0x2013, [0x97] = 0x2014,
    [0x98] = 0x02DC, [0x99] = 0x2122, [0x9A] = 0x0161, [0x9B] = 0x203A,
    [0x9C] = 0x0153, [0x9E] = 0x017E, [0x9F] = 0x0178
};

local function isValidUTF8(s)
    if type(utf8) == "table" and type(utf8.len) == "function" then
        return utf8.len(s) ~= nil;
    end;
    local i, len = 1, #s;
    while i <= len do
        local b = s:byte(i);
        if b < 0x80 then
            i = i + 1;
        elseif b >= 0xC2 and b <= 0xDF then
            local b2 = s:byte(i + 1);
            if not b2 or b2 < 0x80 or b2 > 0xBF then return false; end;
            i = i + 2;
        elseif b >= 0xE0 and b <= 0xEF then
            local b2, b3 = s:byte(i + 1), s:byte(i + 2);
            if not b2 or not b3 or b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF then return false; end;
            i = i + 3;
        elseif b >= 0xF0 and b <= 0xF4 then
            local b2, b3, b4 = s:byte(i + 1), s:byte(i + 2), s:byte(i + 3);
            if not b2 or not b3 or not b4 or b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF or b4 < 0x80 or b4 > 0xBF then return false; end;
            i = i + 4;
        else
            return false;
        end;
    end;
    return true;
end;

local function cpToUTF8(cp)
    if type(utf8) == "table" and type(utf8.char) == "function" then
        return utf8.char(cp);
    end;
    if cp < 0x80 then
        return string.char(cp);
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64));
    else
        return string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
        );
    end;
end;

--- Garante que o texto esteja em UTF-8 valido; converte Windows-1252/Latin-1 se necessario.
function SpreadsheetCSV.ensureUTF8(text)
    if type(text) ~= "string" or text == "" then return ""; end;
    if isValidUTF8(text) then
        return text;
    end;

    local out = {};
    for i = 1, #text do
        local b = text:byte(i);
        if b < 128 then
            out[i] = string.char(b);
        else
            local cp = CP1252_MAP[b] or b;
            out[i] = cpToUTF8(cp);
        end;
    end;
    return table.concat(out);
end;

--- Remove UTF-8 BOM se presente (comum em arquivos salvos pelo Excel).
function SpreadsheetCSV.stripBOM(text)
    if type(text) ~= "string" then return ""; end;
    if text:sub(1, 3) == "\239\187\191" then
        return text:sub(4);
    end;
    return text;
end;

--- Detecta automaticamente o delimitador mais provavel (\t, ; ou ,) na primeira linha.
function SpreadsheetCSV.detectDelimiter(text)
    if type(text) ~= "string" or text == "" then
        return ",";
    end;

    local inQuotes = false;
    local tabs, semis, commas = 0, 0, 0;
    local len = #text;

    for i = 1, math.min(len, 4096) do
        local ch = text:sub(i, i);
        if ch == '"' then
            inQuotes = not inQuotes;
        elseif not inQuotes then
            if ch == "\n" or ch == "\r" then
                break;
            elseif ch == "\t" then
                tabs = tabs + 1;
            elseif ch == ";" then
                semis = semis + 1;
            elseif ch == "," then
                commas = commas + 1;
            end;
        end;
    end;

    if tabs > 0 and tabs >= semis and tabs >= commas then
        return "\t";
    elseif semis > commas then
        return ";";
    end;
    return ",";
end;

--- Faz o parse de um texto CSV/TSV e retorna uma matriz 2D (rows[r][c]) e maxCols.
function SpreadsheetCSV.parse(text, delimiter)
    text = SpreadsheetCSV.stripBOM(text);
    text = SpreadsheetCSV.ensureUTF8(text);
    if text == "" then
        return {}, 0;
    end;

    delimiter = delimiter or SpreadsheetCSV.detectDelimiter(text);

    local rows = {};
    local currentRow = {};
    local fieldChars = {};
    local inQuotes = false;
    local i = 1;
    local len = #text;
    local maxCols = 0;

    local function pushField()
        local val = table.concat(fieldChars);
        fieldChars = {};
        table.insert(currentRow, val);
    end;

    local function pushRow()
        pushField();
        if #currentRow > maxCols then
            maxCols = #currentRow;
        end;
        table.insert(rows, currentRow);
        currentRow = {};
    end;

    while i <= len do
        local ch = text:sub(i, i);

        if inQuotes then
            if ch == '"' then
                if i < len and text:sub(i + 1, i + 1) == '"' then
                    table.insert(fieldChars, '"');
                    i = i + 1;
                else
                    inQuotes = false;
                end;
            else
                table.insert(fieldChars, ch);
            end;
        else
            if ch == '"' and #fieldChars == 0 then
                inQuotes = true;
            elseif ch == delimiter then
                pushField();
            elseif ch == "\r" then
                if i < len and text:sub(i + 1, i + 1) == "\n" then
                    i = i + 1;
                end;
                pushRow();
            elseif ch == "\n" then
                pushRow();
            else
                table.insert(fieldChars, ch);
            end;
        end;

        i = i + 1;
    end;

    if #fieldChars > 0 or #currentRow > 0 then
        pushRow();
    end;

    return rows, maxCols;
end;

local function escapeField(val, delimiter)
    if val == nil then return ""; end;
    local s = tostring(val);
    if s == "" then return ""; end;

    local needsQuote = s:find(delimiter, 1, true)
        or s:find('"', 1, true)
        or s:find("\n", 1, true)
        or s:find("\r", 1, true);

    if needsQuote then
        s = '"' .. s:gsub('"', '""') .. '"';
    end;
    return s;
end;

--- Serializa via callback getCellFn(r, c) para string CSV ou TSV.
function SpreadsheetCSV.serialize(maxRow, maxCol, getCellFn, delimiter, includeBOM)
    delimiter = delimiter or ";";
    local lines = {};

    for r = 1, maxRow do
        local cols = {};
        for c = 1, maxCol do
            cols[c] = escapeField(getCellFn(r, c), delimiter);
        end;
        lines[r] = table.concat(cols, delimiter);
    end;

    local output = table.concat(lines, "\r\n");
    if includeBOM then
        output = "\239\187\191" .. output;
    end;
    return output;
end;

return SpreadsheetCSV;
