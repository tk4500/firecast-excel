-- Avaliador de formulas estilo Excel em Lua (suporta referencias entre abas: Aba2!A1, protecao de strings e cache)
SpreadsheetFormula = {};

function SpreadsheetFormula.colIndexToName(col)
    local name = "";
    local n = math.floor(tonumber(col) or 1);
    while n > 0 do
        local rem = (n - 1) % 26;
        name = string.char(65 + rem) .. name;
        n = math.floor((n - 1) / 26);
    end;
    return name;
end;

function SpreadsheetFormula.colNameToIndex(name)
    if type(name) ~= "string" then return nil; end;
    name = name:upper();
    local col = 0;
    for i = 1, #name do
        local b = name:byte(i);
        if b < 65 or b > 90 then return nil; end;
        col = col * 26 + (b - 64);
    end;
    return col;
end;

function SpreadsheetFormula.parseCellRef(ref)
    if type(ref) ~= "string" then return nil, nil; end;
    local colStr, rowStr = ref:match("^%$?([A-Za-z]+)%$?(%d+)$");
    if not colStr or not rowStr then
        return nil, nil;
    end;
    local c = SpreadsheetFormula.colNameToIndex(colStr);
    local r = tonumber(rowStr);
    if not c or not r or r < 1 then
        return nil, nil;
    end;
    return r, c;
end;

local function toNum(v)
    if type(v) == "number" then return v; end;
    if type(v) == "string" then
        local s = v:gsub(",", "."):match("^%s*(.-)%s*$");
        return tonumber(s);
    end;
    return nil;
end;

local function formatNumber(n)
    if n == nil then return ""; end;
    if math.abs(n - math.floor(n + 0.5)) < 1e-10 then
        return tostring(math.floor(n + 0.5));
    end;
    local s = string.format("%.6f", n);
    s = s:gsub("0+$", ""):gsub("%.$", "");
    return s;
end;

local function flattenArgs(...)
    local out = {};
    for i = 1, select("#", ...) do
        local v = select(i, ...);
        if type(v) == "table" and v.__isRange then
            for _, item in ipairs(v) do
                table.insert(out, item);
            end;
        else
            table.insert(out, v);
        end;
    end;
    return out;
end;

local function createFormulaEnv()
    local env = {
        SUM = function(...)
            local total = 0;
            for _, v in ipairs(flattenArgs(...)) do
                local n = toNum(v);
                if n then total = total + n; end;
            end;
            return total;
        end,
        AVERAGE = function(...)
            local total, count = 0, 0;
            for _, v in ipairs(flattenArgs(...)) do
                local n = toNum(v);
                if n then total = total + n; count = count + 1; end;
            end;
            if count == 0 then return 0; end;
            return total / count;
        end,
        MIN = function(...)
            local best = nil;
            for _, v in ipairs(flattenArgs(...)) do
                local n = toNum(v);
                if n and (best == nil or n < best) then best = n; end;
            end;
            return best or 0;
        end,
        MAX = function(...)
            local best = nil;
            for _, v in ipairs(flattenArgs(...)) do
                local n = toNum(v);
                if n and (best == nil or n > best) then best = n; end;
            end;
            return best or 0;
        end,
        COUNT = function(...)
            local count = 0;
            for _, v in ipairs(flattenArgs(...)) do
                if toNum(v) ~= nil then count = count + 1; end;
            end;
            return count;
        end,
        IF = function(cond, tVal, fVal)
            if cond then return tVal; else return fVal; end;
        end,
        ROUND = function(val, dec)
            local n = toNum(val) or 0;
            local d = math.floor(toNum(dec) or 0);
            local mult = 10 ^ d;
            return math.floor(n * mult + 0.5) / mult;
        end,
        ABS = function(val) return math.abs(toNum(val) or 0); end,
        SQRT = function(val) return math.sqrt(toNum(val) or 0); end,
        POWER = function(a, b) return (toNum(a) or 0) ^ (toNum(b) or 0); end,
        LOG10 = function(val) return math.log(toNum(val) or 1, 10); end,
    };

    env.SOMA = env.SUM;
    env.MEDIA = env.AVERAGE;
    env.CONT = env.COUNT;
    env.SE = env.IF;
    env.ARRED = env.ROUND;
    env.RAIZ = env.SQRT;
    env.POTENCIA = env.POWER;
    env.__RANGE = function(...)
        local t = { __isRange = true };
        for i = 1, select("#", ...) do t[i] = select(i, ...); end;
        return t;
    end;

    return env;
end;

local FORMULA_ENV = createFormulaEnv();
local BLOCKED_KEYWORDS = {
    ["function"] = true, ["while"] = true, ["repeat"] = true,
    ["for"] = true, ["do"] = true, ["local"] = true, ["end"] = true
};

local function extractStringsAndNormalize(input)
    local out = {};
    local strings = {};
    local i = 1;
    local len = #input;

    while i <= len do
        local ch = input:sub(i, i);
        if ch == '"' then
            local chars = {};
            i = i + 1;
            while i <= len do
                local c = input:sub(i, i);
                if c == '"' then
                    if i < len and input:sub(i + 1, i + 1) == '"' then
                        table.insert(chars, '"');
                        i = i + 1;
                    else
                        break;
                    end;
                else
                    table.insert(chars, c);
                end;
                i = i + 1;
            end;
            table.insert(strings, table.concat(chars));
            table.insert(out, "\1STR" .. tostring(#strings) .. "\1");
        elseif ch == ";" then
            table.insert(out, ",");
        elseif ch == "<" and input:sub(i + 1, i + 1) == ">" then
            table.insert(out, "~=");
            i = i + 1;
        elseif ch == "=" then
            local prev = i > 1 and input:sub(i - 1, i - 1) or "";
            local nxt = i < len and input:sub(i + 1, i + 1) or "";
            if prev ~= "<" and prev ~= ">" and prev ~= "~" and prev ~= "=" and nxt ~= "=" then
                table.insert(out, "==");
            else
                table.insert(out, ch);
            end;
        elseif ch == "&" then
            table.insert(out, "..");
        else
            table.insert(out, ch);
        end;
        i = i + 1;
    end;

    return table.concat(out), strings;
end;

function SpreadsheetFormula.evaluate(rawValue, getRawFn, visited, cache, selfKey)
    if rawValue == nil then return ""; end;
    if cache ~= nil and selfKey ~= nil and cache[selfKey] ~= nil then
        return cache[selfKey];
    end;

    local s = tostring(rawValue);
    if s:sub(1, 1) ~= "=" then
        if cache ~= nil and selfKey ~= nil then cache[selfKey] = s; end;
        return s;
    end;

    visited = visited or {};
    local expr = s:sub(2):match("^%s*(.-)%s*$");
    if expr == "" then return ""; end;

    local strings;
    expr, strings = extractStringsAndNormalize(expr);

    for word in expr:gmatch("[A-Za-z_][A-Za-z0-9_]*") do
        if BLOCKED_KEYWORDS[word:lower()] then
            return "#ERRO!";
        end;
    end;

    local function evalCellValue(r, c, tabName)
        local key = (tabName or "") .. "!" .. r .. "," .. c;
        if cache ~= nil and cache[key] ~= nil then
            return cache[key];
        end;
        if visited[key] then
            error("#CICLO!");
        end;
        visited[key] = true;
        local cellRaw = getRawFn(r, c, tabName);
        local res = SpreadsheetFormula.evaluate(cellRaw, getRawFn, visited, cache, key);
        visited[key] = nil;
        return res;
    end;

    local function toLuaLiteral(val)
        local n = toNum(val);
        if n ~= nil then return tostring(n); end;
        if val == nil or val == "" then return "0"; end;
        return string.format("%q", tostring(val));
    end;

    local function expandRange(tabName, refA, refB)
        local r1, c1 = SpreadsheetFormula.parseCellRef(refA);
        local r2, c2 = SpreadsheetFormula.parseCellRef(refB);
        if not r1 or not r2 then return "0"; end;
        local rMin, rMax = math.min(r1, r2), math.max(r1, r2);
        local cMin, cMax = math.min(c1, c2), math.max(c1, c2);
        if (rMax - rMin + 1) * (cMax - cMin + 1) > 2000 then
            error("#LIMITE!");
        end;
        local vals = {};
        for r = rMin, rMax do
            for c = cMin, cMax do
                table.insert(vals, toLuaLiteral(evalCellValue(r, c, tabName)));
            end;
        end;
        return "__RANGE(" .. table.concat(vals, ",") .. ")";
    end;

    -- Intervalos entre abas: Aba2!A1:B5
    expr = expr:gsub("([A-Za-z0-9_]+)!([%$]?[A-Za-z]+%$?%d+)%s*:%s*([%$]?[A-Za-z]+%$?%d+)", function(tabName, refA, refB)
        return expandRange(tabName, refA, refB);
    end);

    -- Intervalos na aba atual: A1:B5
    expr = expr:gsub("(%$?[A-Za-z]+%$?%d+)%s*:%s*(%$?[A-Za-z]+%$?%d+)", function(refA, refB)
        return expandRange(nil, refA, refB);
    end);

    -- Celula em outra aba: Aba2!A1
    expr = expr:gsub("([A-Za-z0-9_]+)!(%$?[A-Za-z]+%$?%d+)", function(tabName, ref)
        local r, c = SpreadsheetFormula.parseCellRef(ref);
        if not r then return tabName .. "!" .. ref; end;
        return toLuaLiteral(evalCellValue(r, c, tabName));
    end);

    -- Celula na aba atual: A1 (ignora chamadas como LOG10()
    expr = expr:gsub("(%$?[A-Za-z]+%$?%d+)(%s*%(?)", function(ref, paren)
        if paren ~= "" and paren:find("(", 1, true) then
            return ref .. paren;
        end;
        local r, c = SpreadsheetFormula.parseCellRef(ref);
        if not r then return ref .. paren; end;
        return toLuaLiteral(evalCellValue(r, c, nil)) .. paren;
    end);

    expr = expr:gsub("([A-Za-z_][A-Za-z0-9_]*)%s*%(", function(fn)
        return fn:upper() .. "(";
    end);

    expr = expr:gsub("\1STR(%d+)\1", function(idx)
        return string.format("%q", strings[tonumber(idx)] or "");
    end);

    local chunk, _ = load("return " .. expr, "formula", "t", FORMULA_ENV);
    if not chunk then return "#ERRO!"; end;

    local ok, result = pcall(chunk);
    local finalRes;
    if not ok then
        local msg = tostring(result);
        if msg:find("#CICLO!", 1, true) then finalRes = "#CICLO!";
        elseif msg:find("#LIMITE!", 1, true) then finalRes = "#LIMITE!";
        else finalRes = "#ERRO!";
        end;
    elseif type(result) == "number" then
        finalRes = formatNumber(result);
    elseif type(result) == "boolean" then
        finalRes = result and "VERDADEIRO" or "FALSO";
    elseif result == nil then
        finalRes = "";
    else
        finalRes = tostring(result);
    end;

    if cache ~= nil and selfKey ~= nil then
        cache[selfKey] = finalRes;
    end;
    return finalRes;
end;

return SpreadsheetFormula;
